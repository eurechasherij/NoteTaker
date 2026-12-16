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
            outputFolder: NSHomeDirectory() + "/Personal/recall/raw/meetings",
            claudePath: NSHomeDirectory() + "/.local/bin/claude",
            summarize: true,
            // Meetings whose title has one of these words stay in the app and never reach the wiki.
            privateKeywords: "pentest, pen-test, resecure",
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

    static func loadAll() -> [Meeting] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? decoder.decode(Meeting.self, from: Data(contentsOf: $0.appendingPathComponent("meeting.json"))) }
            .sorted { $0.start > $1.start }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var meetings = Meeting.loadAll()
    @Published private(set) var recording: Meeting?
    @Published var lastError: String?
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

    func startRecording(event: EKEvent?) {
        guard recording == nil else { return }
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
            upsert(meeting)
            lastError = nil
        } catch {
            speakers.stop()
            try? FileManager.default.removeItem(at: meeting.dir)
            lastError = error.localizedDescription
        }
    }

    func joinAndRecord(_ event: EKEvent) {
        if let link = event.meetLink { NSWorkspace.shared.open(link) }
        startRecording(event: event)
    }

    func stopRecording() {
        guard var meeting = recording else { return }
        recorder?.stop()
        recorder = nil
        speakers.stop()
        recording = nil
        meeting.end = Date()
        process(meeting)
    }

    func retranscribe(_ meeting: Meeting) { process(meeting) }

    func renameSpeaker(in meeting: Meeting, from old: String, to new: String) {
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
