import Foundation

final class HealthSyncStore: @unchecked Sendable {
    static let live = HealthSyncStore(defaults: .standard)

    private enum Key {
        static let enabled = "fitness.health-sync.enabled"
        static let lastSyncedAt = "fitness.health-sync.last-synced-at"

        static let ouraEnabled = "fitness.health-sync.oura-enabled"
        static let ouraStart = "fitness.health-sync.oura-start"
        static let ouraAnchor = "fitness.health-sync.oura-anchor"
        static let nutritionEnabled = "fitness.health-sync.nutrition-enabled"
        static let nutritionStart = "fitness.health-sync.nutrition-start"
        static let recentStart = "fitness.health-sync.recent-start"
        static func checkpoint(for kind: HealthMetricKind) -> String {
            switch kind {
            case .bodyWeight, .bodyFatPercentage: anchor(for: kind)
            default: anchor(for: kind) + ".recent"
            }
        }

        static func anchor(for kind: HealthMetricKind) -> String {
            "fitness.health-sync.anchor.\(kind.rawValue)"
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        defaults.bool(forKey: Key.enabled)
    }

    var ouraEnabled: Bool {
        get { defaults.bool(forKey: Key.ouraEnabled) }
        set { defaults.set(newValue, forKey: Key.ouraEnabled) }
    }

    var ouraAnchor: Data? {
        get { defaults.data(forKey: Key.ouraAnchor) }
        set { defaults.set(newValue, forKey: Key.ouraAnchor) }
    }

    func ouraStart(now: Date) -> Date {
        recentStart(key: Key.ouraStart, now: now, calendar: .current)
    }

    var nutritionEnabled: Bool {
        get { defaults.bool(forKey: Key.nutritionEnabled) }
        set { defaults.set(newValue, forKey: Key.nutritionEnabled) }
    }

    var lastSyncedAt: Date? {
        defaults.object(forKey: Key.lastSyncedAt) as? Date
    }

    func setEnabled(_ isEnabled: Bool) {
        defaults.set(isEnabled, forKey: Key.enabled)
    }

    // Keep a stable predicate across pages, app restarts and extended offline periods.
    // The first bounded query gets a fresh anchor. Rails deduplicates by sample UUID.
    func importStart(for kind: HealthMetricKind, now: Date, calendar: Calendar = .current) -> Date? {
        switch kind {
        case .bodyWeight, .bodyFatPercentage: return nil
        default:
            let key = HealthMetricKind.nutrition.contains(kind) ? Key.nutritionStart : Key.recentStart
            return recentStart(key: key, now: now, calendar: calendar)
        }
    }

    private func recentStart(key: String, now: Date, calendar: Calendar) -> Date {
        if let saved = defaults.object(forKey: key) as? Date { return saved }
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        defaults.set(start, forKey: key)
        return start
    }

    func anchor(for kind: HealthMetricKind) -> Data? {
        defaults.data(forKey: Key.checkpoint(for: kind))
    }

    func saveAnchor(_ anchor: Data, for kind: HealthMetricKind) {
        defaults.set(anchor, forKey: Key.checkpoint(for: kind))
    }

    func saveLastSyncedAt(_ date: Date) {
        defaults.set(date, forKey: Key.lastSyncedAt)
    }

    func reset() {
        defaults.removeObject(forKey: Key.ouraEnabled)
        defaults.removeObject(forKey: Key.ouraStart)
        defaults.removeObject(forKey: Key.ouraAnchor)
        defaults.removeObject(forKey: Key.enabled)
        defaults.removeObject(forKey: Key.lastSyncedAt)
        defaults.removeObject(forKey: Key.recentStart)
        defaults.removeObject(forKey: Key.nutritionStart)
        defaults.removeObject(forKey: Key.nutritionEnabled)
        HealthMetricKind.allCases.forEach { kind in
            defaults.removeObject(forKey: Key.anchor(for: kind))
            defaults.removeObject(forKey: Key.checkpoint(for: kind))
        }
    }
}
