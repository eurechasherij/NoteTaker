import AppKit
import EventKit
import Foundation

enum Setting {
    static let model = "whisperModel"
    static let vadModel = "vadModel"
    static let language = "language"
    static let yourName = "yourName"
    static let outputFolder = "outputFolder"
    static let claudePath = "claudePath"
    static let summarize = "summarize"
    static let privateKeywords = "privateKeywords"

    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }

    static func register() {
        UserDefaults.standard.register(defaults: [
            language: "auto",
            yourName: NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me",
            outputFolder: NSHomeDirectory() + "/Documents/NoteTaker",
            claudePath: NSHomeDirectory() + "/.local/bin/claude",
            summarize: true,
            // Meetings whose title has one of these words stay in the app folder, not the notes folder.
            privateKeywords: "",
        ])
    }
}

struct Meeting: Codable, Identifiable, Hashable {
    enum Status: String, Codable { case recording, transcribing, summarizing, done, failed }

    var id = UUID()
    var title: String
    var start = Date()
    var end: Date?
    var attendees: [String] = []
    var status = Status.recording
    var notePath: String?
    var error: String?
    /// What you type in the window while the meeting runs; it goes into the note and the summary.
    var notes = ""

    init(title: String) { self.title = title }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        attendees = try c.decodeIfPresent([String].self, forKey: .attendees) ?? []
        status = try c.decode(Status.self, forKey: .status)
        notePath = try c.decodeIfPresent(String.self, forKey: .notePath)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NoteTaker/meetings")

    var dir: URL { Self.root.appendingPathComponent(id.uuidString) }
    var speakersFile: URL { dir.appendingPathComponent("speakers.jsonl") }

    func save() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .prettyPrinted
        try encoder.encode(self).write(to: dir.appendingPathComponent("meeting.json"))
    }

    static func load(_ dir: URL) -> Meeting? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Meeting.self, from: Data(contentsOf: dir.appendingPathComponent("meeting.json")))
    }

    static func loadAll() -> [Meeting] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap(load).sorted { $0.start > $1.start }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var meetings = Meeting.loadAll()
    @Published private(set) var recording: Meeting?
    @Published var lastError: String?
    /// Recording time for the menu bar. A TimelineView or Text(style: .timer) in a MenuBarExtra label
    /// re-renders without pause, pins a CPU core and starves the main thread.
    @Published private(set) var elapsed = ""
    private var elapsedTimer: Timer?
    /// Set by the menu bar label, which can open SwiftUI windows; the app delegate cannot.
    var openMeetings: (() -> Void)?

    let calendar = CalendarModel()
    private var recorder: Recorder?
    private let speakers = SpeakerServer()

    private init() {
        Setting.register()
        try? FileManager.default.createDirectory(at: Meeting.root, withIntermediateDirectories: true)
        // A meeting left mid-pipeline by a quit or crash is picked up again.
        for meeting in meetings where meeting.status == .transcribing || meeting.status == .summarizing { process(meeting) }
        for var meeting in meetings where meeting.status == .recording {
            meeting.end = meeting.end ?? meeting.start
            process(meeting)
        }
        Task { await calendar.connect() }
    }

    @discardableResult
    func startRecording(event: EKEvent?) -> Meeting.ID? {
        guard recording == nil else { return recording?.id }
        let event = event ?? calendar.current()
        var meeting = Meeting(title: event?.title ?? "Meeting \(Date().formatted(date: .abbreviated, time: .shortened))")
        meeting.attendees = event?.attendeeNames ?? []
        do {
            try meeting.save()
            speakers.start(writingTo: meeting.speakersFile)
            let recorder = Recorder(dir: meeting.dir, start: meeting.start)
            try recorder.start()
            self.recorder = recorder
            recording = meeting
            elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.elapsed = Pipeline.clock(Date().timeIntervalSince(meeting.start)) }
            }
            upsert(meeting)
            lastError = nil
            return meeting.id
        } catch {
            speakers.stop()
            try? FileManager.default.removeItem(at: meeting.dir)
            lastError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func joinAndRecord(_ event: EKEvent) -> Meeting.ID? {
        if let link = event.meetLink { NSWorkspace.shared.open(link) }
        return startRecording(event: event)
    }

    func setNotes(_ notes: String, for id: Meeting.ID) {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        meetings[i].notes = notes
        if recording?.id == id { recording?.notes = notes }
        try? meetings[i].save()
    }

    func stopRecording() {
        guard var meeting = recording else { return }
        meeting.notes = meetings.first { $0.id == meeting.id }?.notes ?? meeting.notes
        recorder?.stop()
        recorder = nil
        speakers.stop()
        recording = nil
        elapsedTimer?.invalidate()
        elapsed = ""
        meeting.end = Date()
        process(meeting)
    }

    func retranscribe(_ meeting: Meeting) { process(meeting) }

    func renameSpeaker(in meeting: Meeting, from old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard let path = meeting.notePath, !old.isEmpty, !new.isEmpty,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try? text.replacingOccurrences(of: "] \(old): ", with: "] \(new): ").write(toFile: path, atomically: true, encoding: .utf8)
        objectWillChange.send()
    }

    func delete(_ meeting: Meeting) {
        try? FileManager.default.trashItem(at: meeting.dir, resultingItemURL: nil)
        meetings.removeAll { $0.id == meeting.id }
    }

    private func process(_ meeting: Meeting) {
        let settings = Pipeline.Settings.current()
        Task.detached {
            await Pipeline(settings: settings).run(meeting) { updated in
                Task { @MainActor in self.upsert(updated) }
            }
        }
    }

    private func upsert(_ meeting: Meeting) {
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) { meetings[i] = meeting } else { meetings.insert(meeting, at: 0) }
    }
}
