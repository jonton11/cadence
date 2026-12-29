import Foundation
import Security

enum HomeWidgetKind {
    static let workout = "cadence.home.workout"
    static let routine = "cadence.home.routine"
}

enum HomeWidgetCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

struct HomeWidgetSnapshot: Codable, Equatable {
    static let version = 2

    var version: Int
    var accountID: UUID
    var writtenAt: Date
    var expiresAt: Date
    var reloadAt: Date
    var workout: Workout
    var routine: Routine

    struct NextSet: Codable, Hashable {
        var exercise: String
        var label: String
        var reps: String
        var load: String?
    }

    struct Workout: Codable, Equatable {
        enum Kind: String, Codable {
            case resume
            case upNext
            case suggested
            case saved
            case unavailable
            case empty
            case setup
            case choose
        }

        var kind: Kind
        var title: String
        var detail: String
        var sessionID: UUID?
        var templateID: UUID?
        var stepID: UUID?
        var stepIndex: Int?
        var stepCount: Int
        var completed: Int
        var total: Int
        var nextSet: NextSet?

        var kicker: String {
            switch kind {
            case .resume: "Resume"
            case .upNext: "Up next"
            case .suggested: "Suggested"
            case .saved: "Saved workout"
            case .unavailable: "Split"
            case .empty, .setup, .choose: "Workout"
            }
        }

        var showsStepMarks: Bool {
            kind == .upNext && stepCount > 0 && stepIndex != nil
        }
    }

    struct Routine: Codable, Equatable {
        enum Kind: String, Codable {
            case pinned
            case empty
        }

        var kind: Kind
        var title: String
        var detail: String
        var routineID: UUID?
        var sessionID: UUID?
        var completed: Int
        var total: Int

        var completedToday: Bool?
        var readyToFinish: Bool?
        var resultSummary: String?

        var kicker: String {
            kind == .pinned ? "Dailies" : "Routine"
        }
    }

    func isReadable(at date: Date) -> Bool {
        version == Self.version && writtenAt.timeIntervalSince(date) < 5 * 60 && date < expiresAt
    }
}

enum HomeWidgetTimeline {
    static func nextMidnight(after date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? date.addingTimeInterval(24 * 60 * 60)
    }

    static func expiry(writtenAt: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: writtenAt)
        return calendar.date(byAdding: .day, value: 2, to: start) ?? writtenAt.addingTimeInterval(48 * 60 * 60)
    }

    static func reloadDate(after date: Date, snapshot: HomeWidgetSnapshot?, calendar: Calendar) -> Date {
        let midnight = nextMidnight(after: date, calendar: calendar)
        guard let snapshot else { return midnight }
        return min(midnight, snapshot.expiresAt)
    }
}

enum HomeWidgetLink: Equatable {
    case review(template: UUID, step: UUID?)
    case resume(UUID)
    case checklist(routine: UUID, session: UUID)
    case daily(UUID)
    case picker
    case home

    var url: URL {
        var components = URLComponents()
        components.scheme = "cadence"
        components.host = "widget"
        switch self {
        case .review(let template, let step):
            components.path = "/workout/review"
            var items = [URLQueryItem(name: "template", value: template.uuidString)]
            if let step {
                items.append(URLQueryItem(name: "step", value: step.uuidString))
            }
            components.queryItems = items
        case .resume(let session):
            components.path = "/workout/resume"
            components.queryItems = [URLQueryItem(name: "session", value: session.uuidString)]
        case .checklist(let routine, let session):
            components.path = "/routine/checklist"
            components.queryItems = [
                URLQueryItem(name: "routine", value: routine.uuidString),
                URLQueryItem(name: "session", value: session.uuidString)
            ]
        case .daily(let routine):
            components.path = "/routine/daily"
            components.queryItems = [URLQueryItem(name: "routine", value: routine.uuidString)]
        case .picker:
            components.path = "/routine/picker"
        case .home:
            components.path = "/open"
        }
        return components.url ?? URL(string: "cadence://widget/open")!
    }

    init?(_ url: URL) {
        guard url.scheme == "cadence", url.host == "widget" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func identifier(_ name: String) -> UUID? {
            items.first { $0.name == name }?.value.flatMap(UUID.init)
        }
        switch url.path {
        case "/workout/review":
            guard let template = identifier("template") else { return nil }
            self = .review(template: template, step: identifier("step"))
        case "/workout/resume":
            guard let session = identifier("session") else { return nil }
            self = .resume(session)
        case "/routine/checklist":
            guard let routine = identifier("routine"), let session = identifier("session") else { return nil }
            self = .checklist(routine: routine, session: session)
        case "/routine/daily":
            guard let routine = identifier("routine") else { return nil }
            self = .daily(routine)
        case "/routine/picker":
            self = .picker
        case "/open":
            self = .home
        default:
            return nil
        }
    }

    static func workout(_ workout: HomeWidgetSnapshot.Workout) -> Self {
        switch workout.kind {
        case .resume:
            guard let sessionID = workout.sessionID else { return .home }
            return .resume(sessionID)
        case .upNext, .suggested, .saved:
            guard let templateID = workout.templateID else { return .home }
            return .review(template: templateID, step: workout.stepID)
        case .unavailable, .empty, .setup, .choose:
            return .home
        }
    }

    static func routine(_ routine: HomeWidgetSnapshot.Routine) -> Self {
        guard routine.kind == .pinned, let routineID = routine.routineID else { return .picker }
        guard let sessionID = routine.sessionID else { return .daily(routineID) }
        return .checklist(routine: routineID, session: sessionID)
    }
}

// One device-only item. The app's session remains in its own default access group.
struct HomeWidgetStore {
    let accessGroup: String?
    var account = "current"

    static var live: Self {
        Self(accessGroup: Bundle.main.object(forInfoDictionaryKey: "WidgetAccessGroup") as? String)
    }

    private var query: [String: Any]? {
        guard let accessGroup, !accessGroup.isEmpty else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrService as String: "cadence.home.snapshot",
            kSecAttrAccount as String: account
        ]
    }

    func read(at date: Date) -> HomeWidgetSnapshot? {
        guard var query else { return nil }
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return Self.decode(data, at: date)
    }

    static func decode(_ data: Data, at date: Date) -> HomeWidgetSnapshot? {
        guard let snapshot = try? HomeWidgetCoding.decoder.decode(HomeWidgetSnapshot.self, from: data),
              snapshot.isReadable(at: date) else { return nil }
        return snapshot
    }

    func write(_ snapshot: HomeWidgetSnapshot) throws {
        guard var query else { throw CocoaError(.fileWriteNoPermission) }
        let attributes: [String: Any] = [
            kSecValueData as String: try HomeWidgetCoding.encoder.encode(snapshot),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            query.merge(attributes) { _, value in value }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    func clear() {
        guard let query else { return }
        SecItemDelete(query as CFDictionary)
    }
}
