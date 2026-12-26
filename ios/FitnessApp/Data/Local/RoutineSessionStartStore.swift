import Foundation

struct RoutineSessionStartStore: Sendable {
    var load: @Sendable () throws -> RoutineSessionStartPayload?
    var save: @Sendable (RoutineSessionStartPayload) throws -> Void
    var clear: @Sendable () throws -> Void

    static let live = RoutineSessionStartStore(database: .shared)

    init(
        load: @escaping @Sendable () throws -> RoutineSessionStartPayload?,
        save: @escaping @Sendable (RoutineSessionStartPayload) throws -> Void,
        clear: @escaping @Sendable () throws -> Void
    ) {
        self.load = load
        self.save = save
        self.clear = clear
    }

    init(database: FitnessLocalDatabase) {
        load = {
            guard let data = try database.data(forKey: RoutineSessionStartStore.storageKey) else {
                return nil
            }
            return try JSONDecoder().decode(RoutineSessionStartPayload.self, from: data)
        }
        save = { payload in
            try database.save(
                JSONEncoder().encode(payload),
                forKey: RoutineSessionStartStore.storageKey
            )
        }
        clear = {
            try database.deleteValue(forKey: RoutineSessionStartStore.storageKey)
        }
    }

    private static let storageKey = "pending_routine_session_start"
}

// One document so the visible checklist and its pending changes commit together.
struct RoutineJournal: Codable {
    enum Change: Codable {
        case start(RoutineSessionStartPayload)
        case check(UUID, completedAt: String?)
        case finish(String)
    }

    var library: [Routine] = []
    var pin: UUID?
    var sessions: [RoutineSession] = []
    var pending: [UUID: [Change]] = [:]
    var recent: [RoutineSession] = []
    // Optional for journals saved before offline renaming.
    var renamed: Set<UUID>?
    var conflicts: [UUID: Routine]?

    func completed(_ id: UUID, on day: Date, calendar: Calendar = .current) -> Bool {
        recent.contains { session in
            guard session.routineID == id, session.status == .completed,
                  let date = session.completedAt?.workoutHistoryDate else { return false }
            return calendar.isDate(date, inSameDayAs: day)
        }
    }
}

struct RoutineJournalStore {
    let database: FitnessLocalDatabase
    let key: String

    static let prefix = "routine_journal:"

    static func storageKey(server: URL?) -> String {
        prefix + (server?.absoluteString ?? "local")
    }

    static var live: Self {
        Self(database: .shared, key: storageKey(server: APICredentialsStorage.rememberedServer))
    }

    func load() throws -> RoutineJournal {
        guard let data = try database.data(forKey: key) else { return RoutineJournal() }
        return try JSONDecoder().decode(RoutineJournal.self, from: data)
    }

    func save(_ journal: RoutineJournal) throws {
        try database.save(JSONEncoder().encode(journal), forKey: key)
    }
}
