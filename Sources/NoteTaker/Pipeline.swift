import Foundation

/// After a recording: transcribe, name the speakers, summarize with Claude Code, write the Markdown note.
struct Pipeline {
    struct Settings {
        var model, vadModel, language, yourName, outputFolder, claudePath: String
        var summarize: Bool
        var privateKeywords: [String]

        static func current() -> Settings {
            Settings(
                model: Setting.string(Setting.model), vadModel: Setting.string(Setting.vadModel),
                language: Setting.string(Setting.language), yourName: Setting.string(Setting.yourName),
                outputFolder: (Setting.string(Setting.outputFolder) as NSString).expandingTildeInPath,
                claudePath: (Setting.string(Setting.claudePath) as NSString).expandingTildeInPath,
                summarize: UserDefaults.standard.bool(forKey: Setting.summarize),
                privateKeywords: Setting.string(Setting.privateKeywords).split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            )
        }
    }

    struct Line { var start: Double; var end: Double; var speaker: String; var text: String }

    let settings: Settings

    func run(_ meeting: Meeting, update: @escaping (Meeting) -> Void) async {
        await Queue.shared.run { runNow(meeting, update: update) }
    }

    private func runNow(_ meeting: Meeting, update: (Meeting) -> Void) {
        var meeting = meeting
        func set(_ status: Meeting.Status, error: String? = nil) {
            // Notes typed in the window while this runs are on disk; keep them.
            meeting.notes = Meeting.load(meeting.dir)?.notes ?? meeting.notes
            meeting.status = status
            meeting.error = error
            try? meeting.save()
            update(meeting)
        }
        do {
            set(.transcribing)
            let lines = try transcribe(meeting)
            set(.summarizing)
            var summaryError: String?
            var summary = ""
            if settings.summarize, !lines.isEmpty {
                do { summary = try Claude.summarize(meeting: meeting, transcript: render(lines), settings: settings) }
                catch { summaryError = "Summary skipped: \(error.localizedDescription)" }
            }
            meeting.notePath = try write(meeting, lines: lines, summary: summary).path
            set(.done, error: summaryError)
        } catch {
            set(.failed, error: error.localizedDescription)
        }
    }

    // MARK: Transcript

    private func transcribe(_ meeting: Meeting) throws -> [Line] {
        let parts = (try FileManager.default.contentsOfDirectory(at: meeting.dir, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "m4a" }
        guard !parts.isEmpty else { throw PipelineError.noAudio }
        guard !settings.model.isEmpty else { throw PipelineError.noModel }

        let whisper = try Transcriber(model: settings.model, vadModel: settings.vadModel, language: settings.language)
        var mic: [Segment] = [], call: [Segment] = []
        var unreadable = 0
        for part in parts.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = part.deletingPathExtension().lastPathComponent
            let offset = (Double(name.split(separator: "-").last ?? "0") ?? 0) / 1000
            // A part still open when the app quit or crashed cannot be read; keep the rest of the meeting.
            guard let segments = try? whisper.transcribe(part, offset: offset) else { unreadable += 1; continue }
            if name.hasPrefix("mic") { mic += segments } else { call += segments }
        }
        guard unreadable < parts.count else { throw PipelineError.unreadableAudio }

        let timeline = Speakers.load(meeting.speakersFile, since: meeting.start)
        let me = timeline.selfName(mic: mic, call: call)
        let callLines = call.map {
            Line(start: $0.start, end: $0.end, speaker: timeline.speaker(from: $0.start, to: $0.end, excluding: me) ?? "Others", text: $0.text)
        }
        // With speakers instead of headphones the mic also hears the call; drop those echoes.
        let micLines = mic.filter { m in !call.contains { Self.isEcho(m, $0) } }
            .map { Line(start: $0.start, end: $0.end, speaker: settings.yourName, text: $0.text) }

        var merged: [Line] = []
        for line in (micLines + callLines).sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, last.speaker == line.speaker {
                if last.text != line.text {
                    merged[merged.count - 1].text += " " + line.text
                    merged[merged.count - 1].end = line.end
                }
            } else {
                merged.append(line)
            }
        }
        return merged
    }

    static func isEcho(_ mic: Segment, _ call: Segment) -> Bool {
        guard mic.start < call.end + 1, call.start < mic.end + 1 else { return false }
        let words = { (s: String) in Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }) }
        let a = words(mic.text), b = words(call.text)
        guard !a.isEmpty else { return true }
        return Double(a.intersection(b).count) / Double(a.union(b).count) >= 0.5
    }

    private func render(_ lines: [Line]) -> String {
        lines.map { "[\(Self.clock($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n\n")
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Note

    func write(_ meeting: Meeting, lines: [Line], summary: String) throws -> URL {
        let recorded = meeting.status != .note
        let url: URL
        if let path = meeting.notePath {
            url = URL(fileURLWithPath: path)
        } else {
            let title = meeting.title.lowercased()
            let isPrivate = settings.privateKeywords.contains { title.contains($0) }
            let folder = isPrivate ? meeting.dir : URL(fileURLWithPath: settings.outputFolder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let day = meeting.start.formatted(.iso8601.year().month().day())
            url = folder.appendingPathComponent("\(day)-\(Self.slug(meeting.title))-\(meeting.id.uuidString.prefix(8).lowercased()).md")
        }

        let speakers = Set(lines.map(\.speaker)).subtracting([settings.yourName, "Others"])
        let participants = (meeting.attendees + speakers.sorted()).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let minutes = Int(((meeting.end ?? meeting.start).timeIntervalSince(meeting.start) / 60).rounded())
        let model = URL(fileURLWithPath: settings.model).deletingPathExtension().lastPathComponent
        var note = """
        # \(meeting.title)

        - ID: `\(meeting.id.uuidString.lowercased())`
        - Date: \(Self.localISO.string(from: meeting.start))
        \(recorded ? "- Duration: \(minutes) min\n" : "")- Participants: \(participants.isEmpty ? "unknown" : participants.joined(separator: ", "))
        - \(recorded ? "Recorded with NoteTaker, transcribed on this Mac with \(model)" : "Written in NoteTaker, not recorded")

        """
        let notes = meeting.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { note += "\n## Your notes\n\n\(notes)\n" }
        if !summary.isEmpty { note += "\n\(summary.trimmingCharacters(in: .whitespacesAndNewlines))\n" }
        if recorded {
            note += "\n## Transcript\n\n"
            note += lines.isEmpty ? "_No speech was found in the recording._\n" : render(lines) + "\n"
        }
        try note.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let localISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()

    static func slug(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let words = folded.split { !$0.isLetter && !$0.isNumber }.prefix(8)
        return words.isEmpty ? "meeting" : words.joined(separator: "-")
    }
}

/// One meeting at a time, so only one Whisper model is ever in memory.
actor Queue {
    static let shared = Queue()
    func run(_ work: () -> Void) { work() }
}

enum PipelineError: LocalizedError {
    case noAudio, noModel, unreadableAudio

    var errorDescription: String? {
        switch self {
        case .noAudio: "No audio was recorded for this meeting."
        case .noModel: "Choose a Whisper model file in Settings, then use Transcribe again."
        case .unreadableAudio: "The audio files could not be read. NoteTaker probably quit while recording."
        }
    }
}
