import SwiftUI
import UserNotifications

// A separate request per local date lets a save cancel just that day's ping.
// No background wake-up or network request is required at delivery time.
struct CheckInPlan {
    static let prefix = "cadence.check-in."
    static let horizon = 45

    static func identifier(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return prefix + "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    static func requests(now: Date, calendar: Calendar, minute: Int, logged: [Date],
                         workingOut: Bool, alreadySent: String?) -> [String: DateComponents] {
        var blocked = Set(logged.map { identifier($0, calendar: calendar) })
        if workingOut { blocked.insert(identifier(now, calendar: calendar)) }
        if let alreadySent { blocked.insert(alreadySent) }
        var days: [String: DateComponents] = [:]
        for offset in 0..<horizon {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now),
                  let time = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day),
                  calendar.isDate(time, inSameDayAs: day), time > now else { continue }
            let id = identifier(day, calendar: calendar)
            guard !blocked.contains(id) else { continue }
            days[id] = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time)
        }
        return days
    }

    // A late response belongs to the date on the notification, even after midnight.
    static func entryDate(_ components: DateComponents, calendar: Calendar, now: Date) -> Date? {
        guard let date = calendar.date(from: components) else { return nil }
        if calendar.isDate(date, inSameDayAs: now) { return now }
        return date < now ? date : nil
    }
}

@MainActor
final class DailyCheckIn: NSObject, ObservableObject {
    static let shared = DailyCheckIn()
    private static let category = "CADENCE_CHECK_IN"
    private static let rest = "LOG_REST_DAY"
    private static let movement = "LOG_MOVEMENT"
    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "checkIn.enabled")
    @Published private(set) var minute = UserDefaults.standard.object(forKey: "checkIn.minute") == nil
        ? 20 * 60 : UserDefaults.standard.integer(forKey: "checkIn.minute")
    @Published private(set) var denied = false
    @Published private(set) var error: String?
    @Published var route: Route?
    struct Route: Identifiable {
        let id = UUID()
        var movementDate: Date?
    }

    private var currentJournal: (scope: String, journal: ActivityJournal)?
    var journal: ActivityJournal {
        let scope = ActivityJournal.scope
        if let currentJournal, currentJournal.scope == scope { return currentJournal.journal }
        let journal = ActivityJournal()
        currentJournal = (scope, journal)
        return journal
    }

    func register() {
        center.delegate = self
        let rest = UNNotificationAction(identifier: Self.rest, title: "Log rest day", options: .authenticationRequired)
        let movement = UNNotificationAction(identifier: Self.movement, title: "Log other movement", options: .foreground)
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [rest, movement],
                                                                intentIdentifiers: [])])
    }

    func setEnabled(_ value: Bool) async {
        if value {
            do {
                denied = try await !center.requestAuthorization(options: [.alert, .sound])
            } catch {
                self.error = "Couldn’t request notifications. Try again."
                return
            }
        }
        enabled = value && !denied
        defaults.set(enabled, forKey: "checkIn.enabled")
        defaults.set(UUID().uuidString, forKey: "checkIn.token")
        refresh()
    }

    func changeTime(_ date: Date) {
        minute = Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
        defaults.set(minute, forKey: "checkIn.minute")
        refresh()
    }

    func signOut() {
        currentJournal = nil
        route = nil
        defaults.removeObject(forKey: "checkIn.token")
        enabled = false
        defaults.set(false, forKey: "checkIn.enabled")
        refresh()
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private func trainingToday() -> Bool {
        if (try? ActiveWorkoutStore.live.loadActive())?.session.status == .active { return true }
        guard let routines = try? RoutineJournalStore.live.load() else { return false }
        return routines.resumable(on: .now).contains { session in
            guard let started = session.startedAt.workoutHistoryDate else { return false }
            return calendar.isDateInToday(started)
        }
    }

    private func loggedDates() -> [Date] {
        let workouts = ActiveWorkoutStore.live.recentWorkouts().sessions.compactMap { $0.completedAt?.workoutHistoryDate }
        let routines = (try? RoutineJournalStore.live.load().recent) ?? []
        return journal.entries.map(\.date) + workouts + routines.compactMap { $0.completedAt?.workoutHistoryDate }
    }

    private var updating = false
    private var dirty = false

    // Serialize changes so an in-flight permission or scheduling callback can't
    // put back a reminder after the user has logged something or signed out.
    func refresh() {
        dirty = true
        guard !updating else { return }
        updating = true
        Task {
            while dirty {
                dirty = false
                await reconcile()
            }
            updating = false
        }
    }

    private func reconcile() async {
        let status = await center.notificationSettings().authorizationStatus
        denied = status == .denied
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(CheckInPlan.prefix) }
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(CheckInPlan.prefix) }
        let now = Date.now
        let today = CheckInPlan.identifier(now, calendar: calendar)
        let previous = defaults.dictionary(forKey: "checkIn.schedule") as? [String: Date] ?? [:]
        if delivered.contains(today) || previous[today].map({ $0 <= now }) == true {
            defaults.set(today, forKey: "checkIn.sent")
        }
        let token = defaults.string(forKey: "checkIn.token")
        let active = enabled && !denied && status != .notDetermined && token != nil && (try? APICredentialsStorage.load()) != nil
        let dates = active ? loggedDates() : []
        let training = active && trainingToday()
        let plan = active ? CheckInPlan.requests(now: now, calendar: calendar, minute: minute, logged: dates,
                                                workingOut: training, alreadySent: defaults.string(forKey: "checkIn.sent")) : [:]
        let stale = delivered.filter { id in
            !active || id != today || training || dates.contains { CheckInPlan.identifier($0, calendar: calendar) == id }
        }
        center.removeDeliveredNotifications(withIdentifiers: stale)
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { plan[$0] == nil })
        var scheduled: [String: Date] = [:]
        error = nil
        for (id, components) in plan.sorted(by: { calendar.date(from: $0.value)! < calendar.date(from: $1.value)! }) {
            if dirty { return }
            let existing = pending.first { $0.identifier == id }
            if (existing?.trigger as? UNCalendarNotificationTrigger)?.dateComponents != components ||
                existing?.content.userInfo["token"] as? String != token {
                let content = UNMutableNotificationContent()
                content.title = "How did today go?"
                content.body = "You haven’t logged anything today."
                content.categoryIdentifier = Self.category
                content.sound = .default
                content.userInfo = ["token": token ?? ""]
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                do {
                    try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                } catch {
                    self.error = "Couldn’t schedule your check-in. Try again."
                    break
                }
            }
            scheduled[id] = calendar.date(from: components)
        }
        defaults.set(scheduled, forKey: "checkIn.schedule")
    }

    private func handle(action: String, token: String, components: DateComponents) {
        guard enabled, defaults.string(forKey: "checkIn.token") == token,
              (try? APICredentialsStorage.load()) != nil,
              let date = CheckInPlan.entryDate(components, calendar: calendar, now: .now) else { return }
        if action == UNNotificationDefaultActionIdentifier {
            route = Route()
            return
        }
        guard !(calendar.isDateInToday(date) && trainingToday()),
              !loggedDates().contains(where: { calendar.isDate($0, inSameDayAs: date) }) else { return }
        if action == Self.rest {
            error = journal.record(ActivityDraft(kind: .restDay, startedAt: date))
        } else if action == Self.movement {
            route = Route(movementDate: date)
        }
        refresh()
    }
}

extension DailyCheckIn: UNUserNotificationCenterDelegate {
    // UIKit transitions the scene as the response finishes. Invoke its
    // completion on the main actor, including when waking from the background.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping @Sendable () -> Void) {
        let request = response.notification.request
        let token = request.content.userInfo["token"] as? String
        let components = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completion() }
            guard let token, let components else { return }
            handle(action: action, token: token, components: components)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        Task { @MainActor in
            completion(shouldPresent(id) ? [.banner, .sound] : [])
        }
    }

    private func shouldPresent(_ id: String) -> Bool {
        enabled && id == CheckInPlan.identifier(.now, calendar: calendar) &&
            !trainingToday() && !loggedDates().contains(where: calendar.isDateInToday)
    }
}

struct CheckInSettings: View {
    @ObservedObject private var reminders = DailyCheckIn.shared
    @Environment(\.openURL) private var openURL
    @State private var requesting = false

    var body: some View {
        Section {
            Toggle("Daily check-in", isOn: Binding(get: { reminders.enabled }, set: { enabled in
                requesting = true
                Task {
                    await reminders.setEnabled(enabled)
                    requesting = false
                }
            }))
            .disabled(requesting)
            if reminders.denied {
                Button("Allow notifications in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            } else if reminders.enabled {
                DatePicker("Reminder time", selection: Binding(get: {
                    Calendar.current.date(bySettingHour: reminders.minute / 60, minute: reminders.minute % 60,
                                          second: 0, of: .now) ?? .now
                }, set: { date in
                    reminders.changeTime(date)
                }), displayedComponents: .hourAndMinute)
            }
            if let message = reminders.error {
                Text(message).foregroundStyle(FitnessPalette.danger)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Remind me if I haven’t logged anything today.")
        }
    }
}
