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
        case check(UUID, completedAt: String?, results: [String: RoutineSetResult]? = nil)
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
    // Optional so existing journals (including unsent renames) still decode.
    var edited: Set<UUID>?
    var created: Set<UUID>?

    var pendingDefinitions: Set<UUID> { (edited ?? []).union(renamed ?? []) }
    // The overlay keeps the last server version available until the PATCH succeeds.
    var archiveTargets: [UUID: Bool]?
    var hasPending: Bool { !pending.isEmpty || !pendingDefinitions.isEmpty || archiveTargets?.isEmpty == false }

    func isArchived(_ routine: Routine) -> Bool {
        archiveTargets?[routine.id] ?? (routine.archivedAt != nil)
    }

    // Keep old records and queued writes intact. An untouched start from
    // a previous day must not take over today's shortcut after a refresh.
    func resumable(on day: Date, calendar: Calendar = .current) -> [RoutineSession] {
        var result: [RoutineSession] = []
        var empty: [RoutineSession] = []
        for session in sessions where session.status == .active {
            guard !session.items.contains(where: { $0.loggedCount > 0 }),
                  let start = session.startedAt.workoutHistoryDate,
                  let id = session.routineID else {
                result.append(session)
                continue
            }
            guard start >= calendar.startOfDay(for: day),
                  !recent.contains(where: {
                      $0.routineID == id && ($0.completedAt?.workoutHistoryDate ?? .distantPast) > start
                  }) else { continue }
            empty.append(session)
        }
        for session in empty.sorted(by: { $0.startedAt > $1.startedAt })
            where !result.contains(where: { $0.routineID == session.routineID }) {
            result.append(session)
        }
        return result
    }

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
