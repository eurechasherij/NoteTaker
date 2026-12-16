import AppKit
import EventKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct NoteTakerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model).environmentObject(model.calendar)
        } label: {
            MenuBarLabel(model: model, calendar: model.calendar)
        }
        .menuBarExtraStyle(.window)

        Window("Meetings", id: "meetings") {
            MeetingsView().environmentObject(model).environmentObject(model.calendar)
        }
        .defaultSize(width: 900, height: 600)

        Settings { SettingsView() }
    }
}

/// notetaker://record and notetaker://stop, for Shortcuts, Raycast or a script.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Clicking the Dock icon with no window open brings the Meetings window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Task { @MainActor in AppModel.shared.openMeetings?() } }
        return true
    }

    /// Closing the window keeps the app running for the menu bar and recordings.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                switch url.host {
                case "record": AppModel.shared.startRecording(event: nil)
                case "stop": AppModel.shared.stopRecording()
                default: break
                }
            }
        }
    }
}

// MARK: Menu bar

/// The menu bar shows the next meeting and a countdown, like "Cashbook: Daily stan... · in 36m".
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var calendar: CalendarModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        label.onAppear { model.openMeetings = { openWindow(id: "meetings") } }
    }

    @ViewBuilder private var label: some View {
        if let meeting = model.recording {
            Image(systemName: "record.circle.fill")
            Text("\(Self.short(meeting.title)) · \(model.elapsed)")
        } else if let next = calendar.upcoming.first(where: { $0.endDate > calendar.now }), next.startDate.timeIntervalSince(calendar.now) < 12 * 3600 {
            Image(systemName: "waveform")
            Text("\(Self.short(next.title ?? "Meeting")) · \(Self.until(next.startDate, from: calendar.now))")
        } else {
            Image(systemName: "waveform")
        }
    }

    static func short(_ title: String) -> String {
        title.count > 20 ? title.prefix(19).trimmingCharacters(in: .whitespaces) + "\u{2026}" : title
    }

    static func until(_ start: Date, from now: Date) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "now" }
        return minutes < 60 ? "in \(minutes)m" : "in \(minutes / 60)h \(minutes % 60)m"
    }
}

struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var calendar: CalendarModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Setting.model) private var whisperModel = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let meeting = model.recording {
                recording(meeting)
            } else {
                upcoming
            }
            if whisperModel.isEmpty {
                Label("Choose a Whisper model in Settings before your first recording.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if let busy = model.meetings.first(where: { $0.status == .transcribing || $0.status == .summarizing }) {
                Label("\(busy.status == .transcribing ? "Transcribing" : "Summarizing") \(busy.title)", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Meetings") { openWindow(id: "meetings"); NSApp.activate() }
                SettingsLink { Text("Settings") }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func recording(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(meeting.title).font(.headline).lineLimit(2)
            TimelineView(.periodic(from: meeting.start, by: 1)) { context in
                Label(Pipeline.clock(context.date.timeIntervalSince(meeting.start)), systemImage: "record.circle.fill")
                    .foregroundStyle(.red).monospacedDigit()
            }
            Button("Stop and transcribe") { model.stopRecording() }
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var upcoming: some View {
        HStack {
            Text("Next meetings").font(.headline)
            Spacer()
            if let sync = calendar.lastSync {
                Text("synced \(sync.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
            Button { calendar.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh the calendar")
        }
        switch calendar.access {
        case .unknown:
            Text("Connecting to Calendar...").foregroundStyle(.secondary)
        case .denied:
            Text("NoteTaker has no Calendar access. Allow it in System Settings > Privacy & Security > Calendars, and add your Google account in Internet Accounts.")
                .font(.callout).foregroundStyle(.secondary)
        case .granted:
            if calendar.upcoming.isEmpty {
                Text("No meetings in the next 7 days.").foregroundStyle(.secondary)
            }
            ForEach(calendar.upcoming.prefix(4), id: \.eventIdentifier) { event in
                EventRow(event: event, isFirst: event == calendar.upcoming.first)
            }
        }
        Button("Record without a calendar event") { model.startRecording(event: nil) }
            .buttonStyle(.link)
    }
}

struct EventRow: View {
    @EnvironmentObject var model: AppModel
    let event: EKEvent
    let isFirst: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.title ?? "Untitled").font(isFirst ? .body.bold() : .body).lineLimit(1)
            Text(when).font(.caption).foregroundStyle(.secondary)
            if isFirst {
                HStack {
                    if event.meetLink != nil {
                        Button("Join and record") { model.joinAndRecord(event) }.keyboardShortcut(.defaultAction)
                    }
                    Button("Record") { model.startRecording(event: event) }
                }
            }
        }
    }

    private var when: String {
        let start = event.startDate.formatted(Calendar.current.isDateInToday(event.startDate) ? .dateTime.hour().minute() : .dateTime.weekday().day().month().hour().minute())
        let people = event.attendeeNames.count
        return people > 0 ? "\(start), \(people) \(people == 1 ? "guest" : "guests")" : start
    }
}

// MARK: Settings

struct SettingsView: View {
    @AppStorage(Setting.model) private var model = ""
    @AppStorage(Setting.vadModel) private var vadModel = ""
    @AppStorage(Setting.language) private var language = "auto"
    @AppStorage(Setting.yourName) private var yourName = ""
    @AppStorage(Setting.outputFolder) private var outputFolder = ""
    @AppStorage(Setting.claudePath) private var claudePath = ""
    @AppStorage(Setting.summarize) private var summarize = true
    @AppStorage(Setting.privateKeywords) private var privateKeywords = ""

    var body: some View {
        Form {
            Section("Whisper") {
                PathField(title: "Model file", path: $model, prompt: "Choose a ggml .bin model", folder: false)
                PathField(title: "VAD model (Silero)", path: $vadModel, prompt: "Optional, stops invented lines on silence", folder: false)
            }
            Section {
                ForEach(spoken, id: \.self) { code in
                    HStack {
                        Text(Self.name(code))
                        Spacer()
                        Button { spoken = spoken.filter { $0 != code } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove \(Self.name(code))")
                    }
                }
                Picker("Add a language", selection: Binding(get: { "" }, set: { if !$0.isEmpty { spoken += [$0] } })) {
                    Text("Choose...").tag("")
                    ForEach(Transcriber.languages.filter { !spoken.contains($0.code) }, id: \.code) { Text($0.name).tag($0.code) }
                }
            } header: {
                Text("Languages spoken in your meetings")
            } footer: {
                Text(spoken.isEmpty
                     ? "None chosen: Whisper guesses the language of each part, and can mistake short phrases for another language."
                     : "Each part of a meeting is transcribed as the likeliest of these.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notes") {
                TextField("Your name", text: $yourName)
                PathField(title: "Save notes in", path: $outputFolder, prompt: "Folder", folder: true)
                TextField("Keep in app only when the title has", text: $privateKeywords, prompt: Text("comma separated words"))
            }
            Section("Summary") {
                Toggle("Summarize with Claude Code", isOn: $summarize)
                PathField(title: "Claude Code", path: $claudePath, prompt: "Path to the claude command", folder: false)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
    }

    /// Stored as "en, id"; "auto" or empty means none chosen.
    private var spoken: [String] {
        get { language.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "auto" } }
        nonmutating set { language = newValue.isEmpty ? "auto" : newValue.joined(separator: ", ") }
    }

    static func name(_ code: String) -> String {
        Transcriber.languages.first { $0.code == code }?.name ?? code
    }
}

struct PathField: View {
    let title: String
    @Binding var path: String
    let prompt: String
    let folder: Bool

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(path.isEmpty ? prompt : (path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(path.isEmpty || FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath) ? .secondary : Color.red)
                    .lineLimit(1).truncationMode(.middle)
                Button("Choose...") { choose() }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.showsHiddenFiles = true
        if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).deletingLastPathComponent() }
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}
