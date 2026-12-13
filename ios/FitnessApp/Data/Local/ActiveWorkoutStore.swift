import Foundation

struct ActiveWorkoutStore: Sendable {
    private var loadAll: @Sendable () throws -> [ActiveWorkoutState]
    var loadByID: @Sendable (UUID) throws -> ActiveWorkoutState?
    var save: @Sendable (ActiveWorkoutState) throws -> Void
    var remove: @Sendable (UUID) throws -> Void

    static let live = ActiveWorkoutStore(database: .shared)

    init(
        loadAll: @escaping @Sendable () throws -> [ActiveWorkoutState],
        save: @escaping @Sendable (ActiveWorkoutState) throws -> Void,
        remove: @escaping @Sendable (UUID) throws -> Void
    ) {
        self.loadAll = loadAll
        loadByID = { id in try loadAll().first { $0.session.id == id } }
        self.save = save
        self.remove = remove
    }

    init(database: FitnessLocalDatabase, legacyFileURL: URL? = ActiveWorkoutStore.legacyFileURL()) {
        loadAll = {
            try Self.importLegacyWorkout(database: database, fileURL: legacyFileURL)
            return try database.data(forKeysWithPrefix: Self.prefix).map(Self.decodeState)
        }
        loadByID = { id in
            try Self.importLegacyWorkout(database: database, fileURL: legacyFileURL)
            return try database.data(forKey: Self.key(id)).map(Self.decodeState)
        }
        save = { state in
            try database.save(JSONEncoder().encode(state), forKey: Self.key(state.session.id))
        }
        remove = { id in
            try database.deleteValue(forKey: Self.key(id))
        }
    }

    func loadActive() throws -> ActiveWorkoutState? {
        try loadAll().first { $0.session.status == .active }
    }

    func pendingWorkouts() throws -> [ActiveWorkoutState] {
        try loadAll()
            .filter { $0.session.status != .active && $0.hasUnsentChanges }
            .sorted { $0.session.startedAt < $1.session.startedAt }
    }

    private static let prefix = "workout_session."

    private static func key(_ id: UUID) -> String {
        prefix + id.uuidString
    }

    private static func importLegacyWorkout(database: FitnessLocalDatabase, fileURL: URL?) throws {
        // Rename the single-workout document in place, including any unsent mutations.
        if let data = try database.data(forKey: "active_workout") {
            let state = try decodeState(from: data)
            try database.renameValue(forKey: "active_workout", to: key(state.session.id))
        }

        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data = try Data(contentsOf: fileURL)
        let state = try decodeState(from: data)
        let destination = key(state.session.id)
        if let existing = try database.data(forKey: destination) {
            guard try decodeState(from: existing) == state else {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            try database.save(data, forKey: destination)
        }
        try FileManager.default.removeItem(at: fileURL)
    }

    private static func decodeState(from data: Data) throws -> ActiveWorkoutState {
        let decoder = JSONDecoder()

        if let state = try? decoder.decode(ActiveWorkoutState.self, from: data) {
            return state
        }

        return try ActiveWorkoutState(session: decoder.decode(WorkoutSession.self, from: data))
    }

    private static func legacyFileURL() -> URL? {
        guard let directoryURL = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }

        return directoryURL
            .appending(path: "FitnessApp")
            .appending(path: "active_workout_session.json")
    }
}

struct ActiveWorkoutState: Codable, Equatable {
    var session: WorkoutSession
    var workoutTemplate: WorkoutTemplate?
    var pendingSessionCreation: PendingWorkoutSessionCreation?
    var pendingSetUpdates: [PendingWorkoutSessionSetUpdate]
    var pendingSessionUpdate: PendingWorkoutSessionUpdate?
    var syncIssues: [WorkoutSessionSetSyncIssue]
    var sessionSyncNeedsAttention = false

    var needsAttention: Bool {
        sessionSyncNeedsAttention || !syncIssues.isEmpty
    }

    var hasUnsentChanges: Bool {
        pendingSessionCreation != nil || !pendingSetUpdates.isEmpty ||
            pendingSessionUpdate != nil || !syncIssues.isEmpty
    }

    init(
        session: WorkoutSession,
        workoutTemplate: WorkoutTemplate? = nil,
        pendingSessionCreation: PendingWorkoutSessionCreation? = nil,
        pendingSetUpdates: [PendingWorkoutSessionSetUpdate] = [],
        pendingSessionUpdate: PendingWorkoutSessionUpdate? = nil,
        syncIssues: [WorkoutSessionSetSyncIssue] = []
    ) {
        self.session = session
        self.workoutTemplate = workoutTemplate
        self.pendingSessionCreation = pendingSessionCreation
        self.pendingSetUpdates = pendingSetUpdates
        self.pendingSessionUpdate = pendingSessionUpdate
        self.syncIssues = syncIssues
    }

    enum CodingKeys: String, CodingKey {
        case session
        case workoutTemplate = "workout_template"
        case pendingSessionCreation = "pending_session_creation"
        case pendingSetUpdates = "pending_set_updates"
        case pendingSessionUpdate = "pending_session_update"
        case syncIssues = "sync_issues"
        case sessionSyncNeedsAttention = "session_sync_needs_attention"
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case pendingSessionCompletion = "pending_session_completion"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        session = try container.decode(WorkoutSession.self, forKey: .session)
        workoutTemplate = try container.decodeIfPresent(WorkoutTemplate.self, forKey: .workoutTemplate)
        pendingSessionCreation = try container.decodeIfPresent(
            PendingWorkoutSessionCreation.self,
            forKey: .pendingSessionCreation
        )
        pendingSetUpdates = try container.decodeIfPresent(
            [PendingWorkoutSessionSetUpdate].self,
            forKey: .pendingSetUpdates
        ) ?? []
        let currentPendingSessionUpdate = try container.decodeIfPresent(
            PendingWorkoutSessionUpdate.self,
            forKey: .pendingSessionUpdate
        )
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        pendingSessionUpdate = try currentPendingSessionUpdate ?? legacyContainer.decodeIfPresent(
            PendingWorkoutSessionUpdate.self,
            forKey: .pendingSessionCompletion
        )
        sessionSyncNeedsAttention = try container.decodeIfPresent(Bool.self, forKey: .sessionSyncNeedsAttention) ?? false
        syncIssues = try container.decodeIfPresent(
            [WorkoutSessionSetSyncIssue].self,
            forKey: .syncIssues
        ) ?? []
    }
}

struct PendingWorkoutSessionCreation: Codable, Equatable, Identifiable {
    var payload: WorkoutSessionCreatePayload

    var id: UUID {
        payload.id
    }
}

struct PendingWorkoutSessionSetUpdate: Codable, Equatable, Identifiable {
    var setID: UUID
    var payload: WorkoutSessionSetUpdatePayload

    var id: UUID {
        setID
    }

    enum CodingKeys: String, CodingKey {
        case setID = "set_id"
        case payload
    }
}

struct PendingWorkoutSessionUpdate: Codable, Equatable, Identifiable {
    var sessionID: UUID
    var payload: WorkoutSessionStatusPayload

    var id: UUID {
        sessionID
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case payload
    }
}

struct WorkoutSessionSetSyncIssue: Codable, Equatable, Identifiable {
    var setID: UUID
    var payload: WorkoutSessionSetUpdatePayload
    var statusCode: Int?

    var id: UUID {
        setID
    }

    enum CodingKeys: String, CodingKey {
        case setID = "set_id"
        case payload
        case statusCode = "status_code"
    }
}
