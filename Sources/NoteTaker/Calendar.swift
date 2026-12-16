import EventKit
import Foundation
import OSLog

/// Reads Google Calendar through macOS Calendar (System Settings > Internet Accounts > Google).
/// No Google sign-in in the app: macOS keeps the calendar in sync, this re-reads it.
@MainActor
final class CalendarModel: ObservableObject {
    enum Access { case unknown, granted, denied }

    @Published private(set) var access = Access.unknown
    @Published private(set) var upcoming: [EKEvent] = []
    @Published private(set) var lastSync: Date?
    /// Ticks every 20 seconds so the menu bar countdown stays current.
    @Published private(set) var now = Date()

    private let store = EKEventStore()
    private var timer: Timer?
    private var clock: Timer?

    init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        // Moved or cancelled meetings: ask macOS to re-sync every 15 minutes, on top of its own push updates.
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        startClock()
    }

    private func startClock() {
        clock = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    func connect() async {
        let granted = (try? await store.requestFullAccessToEvents()) ?? false
        access = granted ? .granted : .denied
        Logger(subsystem: "dev.re.NoteTaker", category: "calendar").notice("calendar access \(granted ? "granted" : "denied", privacy: .public)")
        refresh()
    }

    func refresh() {
        guard access == .granted else { return }
        store.refreshSourcesIfNecessary()
        reload()
    }

    private func reload() {
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(7 * 86400), calendars: nil)
        upcoming = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled && !declined($0) }
            .sorted { $0.startDate < $1.startDate }
        lastSync = now
        let calendars = Set(upcoming.map(\.calendar.title)).sorted().joined(separator: ", ")
        Logger(subsystem: "dev.re.NoteTaker", category: "calendar").notice("\(self.upcoming.count) upcoming events from: \(calendars, privacy: .private)")
    }

    /// The meeting happening now (started up to 10 minutes early), else nil.
    func current(at date: Date = Date()) -> EKEvent? {
        upcoming.first { $0.startDate.addingTimeInterval(-10 * 60) <= date && date < $0.endDate }
    }

    private func declined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }
}

extension EKEvent {
    var attendeeNames: [String] {
        (attendees ?? []).filter { !$0.isCurrentUser && $0.participantType != .room }.map { participant in
            participant.name ?? participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
        }
    }

    var meetLink: URL? {
        if let url, url.host?.hasSuffix("meet.google.com") == true { return url }
        let text = [location, notes].compactMap { $0 }.joined(separator: " ")
        guard let range = text.range(of: #"https://meet\.google\.com/[a-z\-]+"#, options: .regularExpression) else { return nil }
        return URL(string: String(text[range]))
    }
}
