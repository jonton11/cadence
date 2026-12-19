import Foundation

// A single deadline belongs to the locally active workout. Keep it out of
// server payloads and separate from snapshots rewritten by sync responses.
struct WorkoutRest: Codable, Equatable {
    static let key = "active_rest"
    let sessionID: UUID
    let setID: UUID
    let endsAt: Date
}

struct ActiveWorkoutStore: Sendable {
    private var loadAll: @Sendable () throws -> [ActiveWorkoutState]
    var loadByID: @Sendable (UUID) throws -> ActiveWorkoutState?
    var save: @Sendable (ActiveWorkoutState) throws -> Void
    var remove: @Sendable (UUID) throws -> Void

    static let live = ActiveWorkoutStore(database: .shared)

    // Completed results are a disposable cache, separate from the durable sync queue.
    private var historyDatabase: FitnessLocalDatabase?
    static let historyKey = "recent_workout_results"

    @MainActor
    func rememberCompleted(_ sessions: [WorkoutSession]) throws {
        guard let historyDatabase else { return }
        let history = RecentWorkouts(sessions: sessions + (try cachedSessions()))
        try historyDatabase.save(JSONEncoder().encode(history.sessions), forKey: Self.historyKey)
    }

    func cachedSessions() throws -> [WorkoutSession] {
        guard let data = try historyDatabase?.data(forKey: Self.historyKey) else { return [] }
        return try JSONDecoder().decode([WorkoutSession].self, from: data)
    }

    func recentWorkouts() -> RecentWorkouts {
        let pending = (try? pendingWorkouts()) ?? []
        let pendingIDs = Set(pending.map(\.session.id))
        let cached = ((try? cachedSessions()) ?? []).filter { !pendingIDs.contains($0.id) }
        return RecentWorkouts(sessions: pending.map(\.session) + cached)
    }

    @MainActor
    func refreshRecentWorkouts() async {
        // A failed refresh must never block starting or logging a workout.
        guard let page = try? await WorkoutSessionAPIClient.live.listWorkoutSessions(),
              !Task.isCancelled else { return }
        try? rememberCompleted(page.sessions)
    }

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
        historyDatabase = database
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

    func rest(for session: WorkoutSession, at now: Date) -> WorkoutRest? {
        guard session.status == .active,
              let data = try? historyDatabase?.data(forKey: WorkoutRest.key),
              let rest = try? JSONDecoder().decode(WorkoutRest.self, from: data),
              rest.sessionID == session.id, rest.endsAt > now,
              session.exercises.contains(where: { exercise in
                  exercise.workoutSessionSets.contains { $0.id == rest.setID && $0.completionState.isPerformed }
              }) else { return nil }
        return rest
    }

    func saveResult(_ state: ActiveWorkoutState, rest: WorkoutRest?) throws {
        guard let database = historyDatabase else { return try save(state) }
        try database.save([
            Self.key(state.session.id): JSONEncoder().encode(state),
            WorkoutRest.key: JSONEncoder().encode(rest)
        ])
    }

    func dismissRest(_ rest: WorkoutRest) throws {
        guard let database = historyDatabase,
              let data = try database.data(forKey: WorkoutRest.key),
              try JSONDecoder().decode(WorkoutRest?.self, from: data) == rest else { return }
        try database.deleteValue(forKey: WorkoutRest.key)
    }

    // Only the local finish action advances the rotation. Uploads and retries use save.
    func finish(_ state: ActiveWorkoutState) throws {
        guard let database = historyDatabase,
              var rotation = try? WorkoutRotation.load(from: database),
              rotation.advance(after: state.session) else {
            return try save(state)
        }
        try database.save([
            Self.key(state.session.id): JSONEncoder().encode(state),
            WorkoutRotation.key: JSONEncoder().encode(rotation)
        ])
    }

    func loadActive() throws -> ActiveWorkoutState? {
        try loadAll().first { $0.session.status == .active }
    }

    func pendingWorkouts() throws -> [ActiveWorkoutState] {
        try loadAll()
            .filter { $0.session.status != .active && $0.hasUnsentChanges }
            .sorted { $0.session.startedAt < $1.session.startedAt }
    }

    static let prefix = "workout_session."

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

struct RecentWorkouts {
    let sessions: [WorkoutSession]

    init(sessions: [WorkoutSession] = []) {
        var seen = Set<UUID>()
        self.sessions = Array(sessions.filter {
            $0.status == .completed && seen.insert($0.id).inserted
        }.sorted { $0.startedAt > $1.startedAt }.prefix(50))
    }

    func performances(for exercise: WorkoutSessionExercise, before session: WorkoutSession) -> [Performance] {
        var results: [Performance] = []
        for previous in sessions where previous.id != session.id && previous.startedAt < session.startedAt {
            let matches = previous.exercises.filter {
                $0.selectedExerciseID == exercise.selectedExerciseID &&
                $0.selectedExercise.loadType == exercise.selectedExercise.loadType &&
                $0.workoutSessionSets.contains { $0.completionState.isPerformed && $0.actualReps != nil }
            }
            // A repeated movement in the same workout may have different prescriptions.
            let sameSlot = matches.first {
                exercise.workoutTemplateSlotID != nil && $0.workoutTemplateSlotID == exercise.workoutTemplateSlotID
            }
            guard let match = sameSlot ?? (matches.count == 1 ? matches.first : nil) else { continue }
            results.append(Performance(date: previous.startedAt, exercise: match))
            if results.count == 3 { break }
        }
        return results
    }

    struct Performance {
        let date: String
        let exercise: WorkoutSessionExercise

        func result(for set: WorkoutSessionSet, in current: WorkoutSessionExercise) -> WorkoutSessionSet? {
            let sets = exercise.workoutSessionSets.filter { $0.setType == set.setType }
            let matchingID = sets.first {
                set.workoutTemplateSetPrescriptionID != nil &&
                $0.workoutTemplateSetPrescriptionID == set.workoutTemplateSetPrescriptionID
            }
            // Template edits can recreate IDs. Count warm-ups and working sets independently.
            let ordinal = current.setNumber(for: set) - 1
            let ordered = sets.sorted { $0.position < $1.position }
            guard let result = matchingID ?? (ordinal < ordered.count ? ordered[ordinal] : nil),
                  result.completionState.isPerformed, result.actualReps != nil else { return nil }
            if matchingID == nil, let id = result.workoutTemplateSetPrescriptionID,
               current.workoutSessionSets.contains(where: { $0.workoutTemplateSetPrescriptionID == id }) {
                return nil
            }
            return result
        }
    }
}

struct ActiveWorkoutState: Codable, Equatable {
    var session: WorkoutSession
    var workoutTemplate: WorkoutTemplate?
    var pendingSessionCreation: PendingWorkoutSessionCreation?
    var pendingSwapIDs: Set<UUID>
    var pendingSetUpdates: [PendingWorkoutSessionSetUpdate]
    var pendingSessionUpdate: PendingWorkoutSessionUpdate?
    var syncIssues: [WorkoutSessionSetSyncIssue]
    var sessionSyncNeedsAttention = false

    var needsAttention: Bool {
        sessionSyncNeedsAttention || !syncIssues.isEmpty
    }

    var hasUnsentChanges: Bool {
        pendingSessionCreation != nil || !pendingSwapIDs.isEmpty || !pendingSetUpdates.isEmpty ||
            pendingSessionUpdate != nil || !syncIssues.isEmpty
    }

    init(
        session: WorkoutSession,
        workoutTemplate: WorkoutTemplate? = nil,
        pendingSessionCreation: PendingWorkoutSessionCreation? = nil,
        pendingSwapIDs: Set<UUID> = [],
        pendingSetUpdates: [PendingWorkoutSessionSetUpdate] = [],
        pendingSessionUpdate: PendingWorkoutSessionUpdate? = nil,
        syncIssues: [WorkoutSessionSetSyncIssue] = []
    ) {
        self.session = session
        self.workoutTemplate = workoutTemplate
        self.pendingSessionCreation = pendingSessionCreation
        self.pendingSwapIDs = pendingSwapIDs
        self.pendingSetUpdates = pendingSetUpdates
        self.pendingSessionUpdate = pendingSessionUpdate
        self.syncIssues = syncIssues
    }

    enum CodingKeys: String, CodingKey {
        case session
        case workoutTemplate = "workout_template"
        case pendingSessionCreation = "pending_session_creation"
        case pendingSwapIDs = "pending_swap_ids"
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
        pendingSwapIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingSwapIDs) ?? []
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
    // A correction can outlive the response to the earlier upload.
    var supersededPayload: WorkoutSessionSetUpdatePayload? = nil
    // Rails must see the original set as pending before accepting a replacement.
    var clearBeforeSwap: Bool? = nil

    var id: UUID {
        setID
    }

    enum CodingKeys: String, CodingKey {
        case setID = "set_id"
        case payload
        case supersededPayload = "superseded_payload"
        case clearBeforeSwap = "clear_before_swap"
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
