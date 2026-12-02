@preconcurrency import EventKit
import Foundation
import Combine

struct ScheduleSource: Identifiable {
    let id: String
    let name: String
    let account: String

    init(_ source: EKCalendar) {
        id = source.calendarIdentifier
        name = source.title
        account = source.source.title
    }
}

@MainActor
final class ScheduleStore: ObservableObject {
    @Published private(set) var calendars: [ScheduleSource] = []
    @Published private(set) var lists: [ScheduleSource] = []
    @Published private(set) var hasAccess = false
    @Published var selectedCalendars: Set<String> = [] {
        didSet { UserDefaults.standard.set(selectedCalendars.sorted(), forKey: "passport-calendars") }
    }
    @Published var selectedList = "" {
        didSet { UserDefaults.standard.set(selectedList, forKey: "passport-reminders") }
    }

    private let store = EKEventStore()

    init() {
        selectedCalendars = Set(UserDefaults.standard.stringArray(forKey: "passport-calendars") ?? [])
        selectedList = UserDefaults.standard.string(forKey: "passport-reminders") ?? ""
        refreshAuthorization()
    }

    func refreshAuthorization() {
        let hasRemindersAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        hasAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess && hasRemindersAccess
        if hasRemindersAccess { loadReminderLists() }
        if hasAccess { loadSources() }
    }

    func authorize() async throws {
        let calendarAccess = try await store.requestFullAccessToEvents()
        let reminderAccess = try await store.requestFullAccessToReminders()
        refreshAuthorization()
        guard calendarAccess && reminderAccess else {
            throw PassportError("请在 iPhone 设置中允许随身管家完整访问日历和提醒事项。")
        }
    }

    private func loadSources() {
        calendars = store.calendars(for: .event).map(ScheduleSource.init).sorted(by: sourceOrder)
        if UserDefaults.standard.array(forKey: "passport-calendars") == nil {
            selectedCalendars = Set(calendars.map(\.id))
        }
    }

    private func loadReminderLists() {
        lists = store.calendars(for: .reminder).map(ScheduleSource.init).sorted(by: sourceOrder)
        if !lists.contains(where: { $0.id == selectedList }) {
            let preferred = lists.filter { $0.name == "本周工作" }
            selectedList = preferred.count == 1 ? preferred[0].id : ""
        }
    }

    func prepare(profile: WireProfile? = nil) async throws -> PreparedSnapshot {
        refreshAuthorization()
        guard hasAccess else {
            throw PassportError("请先授权访问日历和提醒事项。")
        }
        guard let list = store.calendar(withIdentifier: selectedList), list.allowedEntityTypes.contains(.reminder) else {
            throw PassportError("请选择要同步的提醒事项列表。")
        }
        let chosen = calendars.filter { selectedCalendars.contains($0.id) }
            .compactMap { store.calendar(withIdentifier: $0.id) }
        let now = Date()
        let calendar = passportCalendar()
        let today = calendar.startOfDay(for: now)
        let horizon = calendar.date(byAdding: .day, value: 30, to: today)!
        let events = chosen.isEmpty ? [] : store.events(matching: store.predicateForEvents(
            withStart: today, end: horizon, calendars: chosen
        ))
        let reminders = try await readReminders(list)
        return try makeSnapshot(events: events, reminders: reminders, now: now, calendar: calendar, profile: profile)
    }

    private func readReminders(_ list: EKCalendar) async throws -> [EKReminder] {
        let predicate = store.predicateForReminders(in: [list])
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                if let items {
                    continuation.resume(returning: items.filter { !$0.isCompleted })
                } else {
                    continuation.resume(throwing: PassportError("iPhone 暂时无法读取这个提醒事项列表。"))
                }
            }
        }
    }

    private func sourceOrder(_ first: ScheduleSource, _ second: ScheduleSource) -> Bool {
        first.name.localizedStandardCompare(second.name) == .orderedAscending
    }
}

@MainActor
private func makeSnapshot(events: [EKEvent], reminders: [EKReminder], now: Date,
                          calendar: Calendar, profile: WireProfile?) throws -> PreparedSnapshot {
    let today = calendar.startOfDay(for: now)
    let dateFormat = DateFormatter()
    dateFormat.locale = Locale(identifier: "en_US_POSIX")
    dateFormat.calendar = calendar
    dateFormat.timeZone = passportTimeZone
    dateFormat.dateFormat = "yyyy-MM-dd HH:mm"

    var appointments = Set<Appointment>()
    var trips: [String: Travel] = [:]
    for event in events where event.status != .canceled {
        guard let start = event.startDate, let end = event.endDate, end > today || start >= today else { continue }
        if let trip = travel(from: event, start: start, end: end, calendar: calendar, format: dateFormat) {
            if trip.departEpoch >= Int(today.timeIntervalSince1970) {
                if trips[trip.key]?.seat.isEmpty != false || !trip.seat.isEmpty {
                    trips[trip.key] = trip
                }
            }
            continue
        }
        let title = displayText(event.title, bytes: 108)
        guard !title.isEmpty else { continue }
        appointments.insert(Appointment(title: title, startEpoch: Int(start.timeIntervalSince1970),
            endEpoch: Int(max(end, start).timeIntervalSince1970), allDay: event.isAllDay,
            location: displayText(event.location, bytes: 90)))
    }

    var work: [WorkItem] = []
    var dueToday: [TodayTask] = []
    for reminder in reminders {
        let title = displayText(reminder.title, bytes: 288)
        guard !title.isEmpty else { continue }
        let due = reminder.dueDateComponents.flatMap { calendar.date(from: $0) }
        let epoch = due.map { Int($0.timeIntervalSince1970) }
        work.append(WorkItem(title: title, dueEpoch: epoch))
        if let due, let epoch, calendar.isDate(now, inSameDayAs: due) {
            dueToday.append(TodayTask(title: displayText(title, bytes: 108), dueEpoch: epoch))
        }
    }

    let synced = String(dateFormat.string(from: now).dropFirst(5))
    var snapshot = PassportSnapshot(
        synced: synced, clockEpoch: Int(now.timeIntervalSince1970),
        trips: Array(trips.values.sorted { ($0.departEpoch, $0.number) < ($1.departEpoch, $1.number) }.prefix(16)),
        events: Array(appointments.sorted { ($0.startEpoch, $0.title) < ($1.startEpoch, $1.title) }.prefix(12)),
        tasks: Array(dueToday.sorted { $0.dueEpoch < $1.dueEpoch }.prefix(8)),
        work: Array(work.prefix(16)),
        profile: profile, profileOnly: profile == nil ? nil : false
    )
    let data = try snapshot.encode()
    return PreparedSnapshot(body: data, eventCount: snapshot.events.count, tripCount: snapshot.trips.count,
                            workCount: snapshot.work.count,
                            omitted: appointments.count + trips.count + work.count
                                - snapshot.events.count - snapshot.trips.count - snapshot.work.count,
                            includesProfile: profile != nil)
}
