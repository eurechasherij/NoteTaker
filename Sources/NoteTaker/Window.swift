import AppKit
import EventKit
import SwiftUI

/// What the Meetings window shows on the right.
enum Selection: Hashable {
    case event(String)
    case meeting(Meeting.ID)
}

struct MeetingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var calendar: CalendarModel
    @State private var selection: Selection?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Upcoming") {
                    ForEach(calendar.upcoming.filter { $0.endDate > calendar.now }.prefix(6), id: \.eventIdentifier) { event in
                        EventSidebarRow(event: event, now: calendar.now).tag(Selection.event(event.eventIdentifier))
                    }
                }
                Section("Meetings") {
                    ForEach(model.meetings) { meeting in
                        MeetingSidebarRow(meeting: meeting)
                            .tag(Selection.meeting(meeting.id))
                            .contextMenu { Button("Move to Trash") { model.delete(meeting) } }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            switch selection {
            case let .event(id):
                if let event = calendar.upcoming.first(where: { $0.eventIdentifier == id }) {
                    EventDetail(event: event, select: { selection = $0 })
                } else {
                    UpcomingView(select: { selection = $0 })
                }
            case let .meeting(id):
                if let meeting = model.meetings.first(where: { $0.id == id }) {
                    MeetingDetail(meeting: meeting).id(meeting.id)
                } else {
                    UpcomingView(select: { selection = $0 })
                }
            case nil:
                UpcomingView(select: { selection = $0 })
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { selection = .meeting(model.newNote()) } label: {
                    Label("New note", systemImage: "square.and.pencil")
                }
                .labelStyle(.titleAndIcon)
                .help("Start a note without recording. You can still record into it later.")
                .keyboardShortcut("n", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                if let recording = model.recording {
                    Button { model.stopRecording(); selection = .meeting(recording.id) } label: {
                        Label("Stop recording", systemImage: "stop.circle.fill")
                    }
                    .tint(.red)
                    .labelStyle(.titleAndIcon)
                    .help("Stop and transcribe")
                } else {
                    Button { if let id = model.startRecording(event: nil) { selection = .meeting(id) } } label: {
                        Label("New recording", systemImage: "record.circle")
                    }
                    .labelStyle(.titleAndIcon)
                    .help("Start a new note and record now. A meeting on the calendar right now gives it its title.")
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

// MARK: Sidebar rows

struct EventSidebarRow: View {
    let event: EKEvent
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(event.title ?? "Untitled").lineLimit(1)
            Text(event.startDate.formatted(Calendar.current.isDateInToday(event.startDate)
                    ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute())
                + "  " + MenuBarLabel.until(event.startDate, from: now))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct MeetingSidebarRow: View {
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.title).lineLimit(1)
            HStack(spacing: 6) {
                Text(meeting.start.formatted(date: .abbreviated, time: .shortened))
                switch meeting.status {
                case .recording:
                    TimelineView(.periodic(from: meeting.start, by: 1)) { context in
                        Label(Pipeline.clock(context.date.timeIntervalSince(meeting.start)), systemImage: "circle.fill")
                    }
                    .foregroundStyle(.red)
                case .transcribing, .summarizing: Text("Working...")
                case .failed: Label("Failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                case .note: Text("Note")
                case .done: EmptyView()
                }
            }
            .labelStyle(.titleAndIcon)
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: Upcoming overview

/// Next 7 days, grouped by day: the date on the left, that day's meetings on the right.
struct UpcomingView: View {
    @EnvironmentObject var calendar: CalendarModel
    let select: (Selection) -> Void

    private var days: [(Date, [EKEvent])] {
        let grouped = Dictionary(grouping: calendar.upcoming.filter { $0.endDate > calendar.now }) {
            Calendar.current.startOfDay(for: $0.startDate)
        }
        return grouped.keys.sorted().map { ($0, grouped[$0]!) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Upcoming").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button { calendar.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                }
                if calendar.access == .denied {
                    Text("NoteTaker has no Calendar access. Allow it in System Settings > Privacy & Security > Calendars.")
                        .foregroundStyle(.secondary)
                } else if days.isEmpty {
                    Text(calendar.access == .unknown ? "Waiting for Calendar access..." : "No meetings in the next 7 days.")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(days.enumerated()), id: \.element.0) { index, day in
                            if index > 0 { Divider() }
                            dayRow(day.0, day.1)
                        }
                    }
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
        }
    }

    private func dayRow(_ day: Date, _ events: [EKEvent]) -> some View {
        HStack(alignment: .top, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.formatted(.dateTime.day())).font(.system(size: 28, weight: .medium)).monospacedDigit()
                VStack(alignment: .leading, spacing: 0) {
                    Text(day.formatted(.dateTime.month(.abbreviated)))
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                }
                .foregroundStyle(.secondary)
            }
            .frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(events, id: \.eventIdentifier) { event in
                    Button { select(.event(event.eventIdentifier)) } label: {
                        HStack(spacing: 10) {
                            // The bar is the event's calendar color, so work and personal calendars stay apart.
                            RoundedRectangle(cornerRadius: 1.5).fill(Color(cgColor: event.calendar.cgColor)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title ?? "Untitled").font(.title3)
                                Text(EventDetail.timeRange(event)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Scheduled meeting

struct EventDetail: View {
    @EnvironmentObject var model: AppModel
    let event: EKEvent
    let select: (Selection) -> Void

    static func timeRange(_ event: EKEvent) -> String {
        "\(event.startDate.formatted(date: .omitted, time: .shortened)) \u{2013} \(event.endDate.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(event.title ?? "Untitled").font(.title.bold()).textSelection(.enabled)
                    Text("\(event.startDate.formatted(.dateTime.weekday(.wide).day().month(.wide))), \(Self.timeRange(event))")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Circle().fill(Color(cgColor: event.calendar.cgColor)).frame(width: 8, height: 8)
                        Text(event.calendar.title)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }

                HStack {
                    if event.meetLink != nil {
                        Button { record(join: true) } label: { Label("Join and record", systemImage: "video") }
                            .buttonStyle(.borderedProminent)
                    }
                    Button { record(join: false) } label: { Label("Record", systemImage: "record.circle") }
                        .buttonStyle(.bordered)
                    if let link = event.meetLink {
                        Button("Join without recording") { NSWorkspace.shared.open(link) }.buttonStyle(.link)
                    }
                }
                .controlSize(.large)
                .disabled(model.recording != nil)
                if model.recording != nil {
                    Text("Another meeting is recording. Stop it first.").font(.callout).foregroundStyle(.secondary)
                }

                if !event.attendeeNames.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Guests").font(.headline)
                        ForEach(event.attendeeNames, id: \.self) { Text($0) }
                    }
                }
                if let notes = description, !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Description").font(.headline)
                        Text(notes).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
        }
    }

    /// Google adds "-::~:~::~:~::-" divider lines around its Meet details; they are noise here.
    private var description: String? {
        event.notes?.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.allSatisfy { "-:~".contains($0) } || $0.isEmpty }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func record(join: Bool) {
        let id = join ? model.joinAndRecord(event) : model.startRecording(event: event)
        if let id { select(.meeting(id)) }
    }
}

// MARK: Recorded meeting

struct MeetingDetail: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Setting.yourName) private var yourName = ""
    let meeting: Meeting
    @State private var renaming: String?
    @State private var addingNotes = false
    @State private var newName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                status
                notes
                if meeting.status == .done, let note {
                    NoteSections(text: note.summary)
                    transcript(note.transcript)
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Open note in editor") { if let path = meeting.notePath { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
                        .disabled(meeting.notePath == nil)
                    Button("Show audio in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.dir]) }
                    Button("Transcribe again") { model.retranscribe(meeting) }
                        .disabled(meeting.status != .done && meeting.status != .failed)
                    Divider()
                    Button("Move to Trash", role: .destructive) { model.delete(meeting) }
                        .disabled(meeting.status == .recording)
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .alert("Rename speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let old = renaming { model.renameSpeaker(in: meeting, from: old, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every line by \u{201C}\(renaming ?? "")\u{201D} in this note gets the new name.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if meeting.status == .note {
                TextField("Title", text: Binding(get: { meeting.title }, set: { model.rename(meeting.id, to: $0) }))
                    .font(.title.bold()).textFieldStyle(.plain)
            } else {
                Text(meeting.title).font(.title.bold()).textSelection(.enabled)
            }
            Text(subtitle).foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        var parts = [meeting.start.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())]
        if let end = meeting.end { parts.append("\(max(1, Int(end.timeIntervalSince(meeting.start) / 60))) min") }
        if !meeting.attendees.isEmpty { parts.append(meeting.attendees.joined(separator: ", ")) }
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder private var status: some View {
        switch meeting.status {
        case .note:
            HStack(spacing: 12) {
                Button { model.startRecording(event: nil, into: meeting) } label: { Label("Record into this note", systemImage: "record.circle") }
                    .controlSize(.large)
                    .disabled(model.recording != nil)
                Text(meeting.notePath == nil ? "Saved in the app. It goes to your notes folder once it has text." : "Saved to your notes folder as you type.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .recording:
            HStack(spacing: 12) {
                Circle().fill(.red).frame(width: 12, height: 12)
                TimelineView(.periodic(from: meeting.start, by: 1)) { context in
                    Text(Pipeline.clock(context.date.timeIntervalSince(meeting.start)))
                        .font(.system(size: 28, weight: .medium)).monospacedDigit()
                }
                Text("recording").foregroundStyle(.secondary)
                Spacer()
                Button { model.stopRecording() } label: { Label("Stop recording", systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    .keyboardShortcut(".", modifiers: .command)
            }
            .padding(14)
            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        case .transcribing, .summarizing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(meeting.status == .transcribing
                     ? "Transcribing on this Mac. A 30 minute meeting takes about a minute."
                     : "Writing the summary with Claude...")
            }
            .foregroundStyle(.secondary)
        case .failed:
            HStack(alignment: .firstTextBaseline) {
                Label(meeting.error ?? "Something went wrong.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).textSelection(.enabled)
                Spacer()
                Button("Transcribe again") { model.retranscribe(meeting) }
            }
        case .done:
            if let error = meeting.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
        }
    }

    /// After the meeting an empty notes box is only clutter; it stays a button until asked for.
    @ViewBuilder private var notes: some View {
        if meeting.notes.isEmpty, !addingNotes, meeting.status != .note, meeting.status != .recording {
            Button { addingNotes = true } label: { Label("Add notes", systemImage: "plus") }
                .buttonStyle(.bordered)
        } else {
            notesEditor
        }
    }

    private var notesEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your notes").font(.headline)
            TextEditor(text: Binding(get: { meeting.notes }, set: { model.setNotes($0, for: meeting.id) }))
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: meeting.status == .note ? 320 : meeting.status == .recording ? 180 : 80)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if meeting.notes.isEmpty {
                        Text(meeting.status == .note ? "Write your note." : "Type while you talk. Claude uses these notes for the summary.")
                            .foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                    }
                }
            if meeting.status == .done, !meeting.notes.isEmpty {
                Text("Edits made after the meeting stay in the app until you use Transcribe again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func transcript(_ lines: [TranscriptLine]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Transcript").font(.title3.bold())
            if lines.isEmpty { Text("No speech was found in the recording.").foregroundStyle(.secondary) }
            let colors = speakerColors(lines)
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                let color = colors[line.speaker] ?? .secondary
                let sameSpeaker = index > 0 && lines[index - 1].speaker == line.speaker
                HStack(alignment: .top, spacing: 12) {
                    Text(line.time).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .leading).padding(.top, sameSpeaker ? 0 : 20)
                    // The bar carries the speaker's color down every line, so a long turn stays readable.
                    RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(0.7)).frame(width: 3)
                    VStack(alignment: .leading, spacing: 3) {
                        if !sameSpeaker {
                            Text(line.speaker).fontWeight(.semibold).foregroundStyle(color)
                                .contextMenu { Button("Rename \u{201C}\(line.speaker)\u{201D}...") { newName = ""; renaming = line.speaker } }
                        }
                        Text(line.text).textSelection(.enabled)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, sameSpeaker ? -6 : 4)
            }
        }
    }

    /// A color per person in order of first appearance; you stay gray, "Others" stays gray.
    private func speakerColors(_ lines: [TranscriptLine]) -> [String: Color] {
        let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo]
        var colors: [String: Color] = [:]
        for speaker in lines.map(\.speaker) where colors[speaker] == nil {
            colors[speaker] = speaker == yourName || speaker == "Others" ? .secondary : palette[colors.values.filter { $0 != .secondary }.count % palette.count]
        }
        return colors
    }

    // MARK: Reading the note file

    struct TranscriptLine: Identifiable {
        let id: Int
        let time, speaker, text: String
    }

    private var note: (summary: String, transcript: [TranscriptLine])? {
        guard let path = meeting.notePath, let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let parts = text.components(separatedBy: "\n## Transcript\n")
        // Skip the title and the "- ID:" metadata block; "Your notes" is shown in the editor above.
        let body = parts[0].components(separatedBy: "\n## ").dropFirst()
            .filter { !$0.hasPrefix("Your notes") }.map { "## " + $0 }.joined(separator: "\n")
        let lines = (parts.count > 1 ? parts[1] : "").split(separator: "\n").enumerated().compactMap { i, raw -> TranscriptLine? in
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                  let colon = line[close...].range(of: ": ") else { return nil }
            return TranscriptLine(
                id: i,
                time: String(line[line.index(after: line.startIndex)..<close]),
                speaker: String(line[line.index(close, offsetBy: 2)..<colon.lowerBound]),
                text: String(line[colon.upperBound...])
            )
        }
        return (body, lines)
    }
}

/// The summary part of a note: "## Heading" lines and "- bullet" lines, with inline Markdown (bold, links).
struct NoteSections: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.split(separator: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("## ") {
                    Text(line.dropFirst(3)).font(.title3.bold()).padding(.top, 10)
                } else if line.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\u{2022}").foregroundStyle(.secondary)
                        Text(Self.inline(String(line.dropFirst(2)))).textSelection(.enabled)
                    }
                    .padding(.leading, raw.hasPrefix("  ") ? 18 : 0)
                } else {
                    Text(Self.inline(line)).textSelection(.enabled)
                }
            }
        }
    }

    static func inline(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}
