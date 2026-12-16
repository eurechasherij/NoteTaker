import Foundation

/// Summaries go through the Claude Code CLI on this Mac, so they use your own Claude subscription
/// the supported way. Only the transcript text is sent; the audio never leaves the Mac.
enum Claude {
    static func summarize(meeting: Meeting, transcript: String, settings: Pipeline.Settings) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: settings.claudePath) else { throw ClaudeError.missing(settings.claudePath) }
        let system = """
        You turn a meeting transcript into short notes for \(settings.yourName). The meeting may mix English and \
        Indonesian; always write the notes in English. Output only Markdown with exactly these sections:
        ## Summary (3 to 8 bullets)
        ## Decisions (bullets, or "None")
        ## Action items (bullets as "**Owner**: task", or "None")
        Lines from "Others" are call participants whose name is unknown. Transcripts come from speech recognition and \
        contain mistakes: do not invent facts, and say "unclear" where it is unclear. Never repeat a password, key or \
        token that was said aloud.
        """
        let input = """
        Meeting: \(meeting.title)
        Date: \(meeting.start.formatted(date: .complete, time: .shortened))
        Attendees: \(meeting.attendees.isEmpty ? "unknown" : meeting.attendees.joined(separator: ", "))
        \(meeting.notes.isEmpty ? "" : "\nNotes \(settings.yourName) wrote during the meeting (trust these over the transcript):\n\(meeting.notes)\n")

        Transcript:
        \(transcript)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: settings.claudePath)
        process.arguments = ["-p", "--model", "opus", "--tools", "", "--setting-sources", "", "--no-session-persistence",
                             "--disable-slash-commands", "--system-prompt", system]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 600, execute: timeout)
        DispatchQueue.global().async {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()

        let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !text.isEmpty else {
            let reason = String(decoding: errors.isEmpty ? output : errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ClaudeError.failed(reason.isEmpty ? "exit code \(process.terminationStatus)" : String(reason.prefix(300)))
        }
        return text
    }
}

enum ClaudeError: LocalizedError {
    case missing(String), failed(String)

    var errorDescription: String? {
        switch self {
        case let .missing(path): "Claude Code not found at \(path). Set its path in Settings."
        case let .failed(reason): "Claude Code failed: \(reason)"
        }
    }
}
