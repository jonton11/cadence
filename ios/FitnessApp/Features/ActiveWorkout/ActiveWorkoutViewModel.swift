import Foundation

@MainActor
final class ActiveWorkoutViewModel: ObservableObject {
    @Published private(set) var session: WorkoutSession
    @Published private(set) var workoutTemplate: WorkoutTemplate?
    @Published private(set) var selectedExerciseID: UUID?
    @Published var repDraft = ""
    @Published var loadDraft = ""
    @Published var errorMessage: String?
    @Published private(set) var restEndsAt: Date?
    @Published private(set) var pendingSyncCount = 0
    @Published private(set) var syncIssueCount = 0

    // An in-flight finish and a refresh can both see the same persisted workout.
    private static var syncingSessionIDs = Set<UUID>()
    private var connectionFailed = false
    private let store: ActiveWorkoutStore
    private let createWorkoutSession: (WorkoutSessionCreatePayload) async throws -> WorkoutSession
    private let getWorkoutSession: (UUID) async throws -> WorkoutSession
    private let updateWorkoutSession: (UUID, WorkoutSessionStatusPayload) async throws -> WorkoutSession
    private let updateWorkoutSessionExercise: (UUID, WorkoutSessionExerciseUpdatePayload) async throws -> WorkoutSessionExercise
    private let updateWorkoutSessionSet: (UUID, WorkoutSessionSetUpdatePayload) async throws -> WorkoutSessionSet
    private let createExerciseOption: (WorkoutTemplateExerciseOptionCreatePayload) async throws -> WorkoutTemplateExerciseOption
    private let now: () -> Date
    private var pendingSessionCreation: PendingWorkoutSessionCreation? {
        didSet {
            refreshPendingSyncCount()
        }
    }
    private var pendingSetUpdates: [PendingWorkoutSessionSetUpdate] = [] {
        didSet {
            refreshPendingSyncCount()
        }
    }
    private var pendingSessionUpdate: PendingWorkoutSessionUpdate? {
        didSet {
            refreshPendingSyncCount()
        }
    }
    private var syncIssues: [WorkoutSessionSetSyncIssue] = [] {
        didSet {
            syncIssueCount = syncIssues.count
        }
    }

    init(
        session: WorkoutSession,
        workoutTemplate: WorkoutTemplate? = nil,
        store: ActiveWorkoutStore = .live,
        now: @escaping () -> Date = Date.init,
        createWorkoutSession: @escaping (WorkoutSessionCreatePayload) async throws -> WorkoutSession = { payload in
            try await WorkoutSessionAPIClient.live.createWorkoutSession(payload: payload)
        },
        getWorkoutSession: @escaping (UUID) async throws -> WorkoutSession = { id in
            try await WorkoutSessionAPIClient.live.getWorkoutSession(id: id)
        },
        updateWorkoutSession: @escaping (UUID, WorkoutSessionStatusPayload) async throws -> WorkoutSession = { id, payload in
            try await WorkoutSessionAPIClient.live.updateWorkoutSession(id: id, payload: payload)
        },
        updateWorkoutSessionExercise: @escaping (UUID, WorkoutSessionExerciseUpdatePayload) async throws -> WorkoutSessionExercise = { id, payload in
            try await WorkoutSessionAPIClient.live.updateWorkoutSessionExercise(id: id, payload: payload)
        },
        updateWorkoutSessionSet: @escaping (UUID, WorkoutSessionSetUpdatePayload) async throws -> WorkoutSessionSet = { id, payload in
            try await WorkoutSessionAPIClient.live.updateWorkoutSessionSet(id: id, payload: payload)
        },
        createExerciseOption: @escaping (WorkoutTemplateExerciseOptionCreatePayload) async throws -> WorkoutTemplateExerciseOption = { payload in
            try await WorkoutTemplateAPIClient.live.createExerciseOption(payload)
        }
    ) {
        self.session = session
        self.workoutTemplate = workoutTemplate
        self.store = store
        self.createWorkoutSession = createWorkoutSession
        self.getWorkoutSession = getWorkoutSession
        self.updateWorkoutSession = updateWorkoutSession
        self.updateWorkoutSessionExercise = updateWorkoutSessionExercise
        self.updateWorkoutSessionSet = updateWorkoutSessionSet
        self.createExerciseOption = createExerciseOption
        self.now = now

        if let state = try? store.loadByID(session.id) {
            self.session = state.session
            self.workoutTemplate = state.workoutTemplate ?? workoutTemplate
            pendingSessionCreation = state.pendingSessionCreation
            pendingSetUpdates = state.pendingSetUpdates
            pendingSessionUpdate = state.pendingSessionUpdate
            refreshPendingSyncCount()
            syncIssues = state.syncIssues
            syncIssueCount = state.syncIssues.count
        } else {
            self.session = session
        }

        selectedExerciseID = self.session.exercises.sortedByPosition.first?.id
        prepareDraftForCurrentSet()
    }

    var selectedExercise: WorkoutSessionExercise? {
        guard let selectedExerciseID else {
            return nil
        }

        return session.exercises.first { $0.id == selectedExerciseID }
    }

    var currentSet: WorkoutSessionSet? {
        selectedExercise?.workoutSessionSets.sortedByPosition.first { $0.completionState == .pending }
    }

    var upcomingSetPrescription: UpcomingSetPrescription? {
        if let selectedExercise,
           let set = selectedExercise.workoutSessionSets.sortedByPosition.first(where: { $0.completionState == .pending }) {
            return UpcomingSetPrescription(
                exerciseName: selectedExercise.selectedExercise.name,
                showsExerciseName: false,
                setPosition: set.position,
                setCount: selectedExercise.workoutSessionSets.count,
                plannedLoadValue: set.plannedLoadValue,
                loadType: selectedExercise.selectedExercise.loadType,
                targetRepMin: set.targetRepMin,
                targetRepMax: set.targetRepMax
            )
        }

        let exercises = session.exercises.sortedByPosition
        let laterExercises = exercises.filter { exercise in
            guard let selectedPosition = selectedExercise?.position else {
                return true
            }
            return exercise.position > selectedPosition
        }
        return pendingPrescription(in: laterExercises) ?? pendingPrescription(in: exercises)
    }

    func resetLoggingDraft() {
        prepareDraftForCurrentSet()
        repDraft = ""
    }

    var isSessionComplete: Bool {
        session.exercises.allSatisfy { exercise in
            exercise.workoutSessionSets.allSatisfy { $0.completionState != .pending }
        }
    }

    var substitutionOptions: [WorkoutTemplateExerciseOption] {
        guard let selectedExercise,
              let workoutTemplateSlotID = selectedExercise.workoutTemplateSlotID,
              let slot = workoutTemplate?.slots.first(where: { $0.id == workoutTemplateSlotID }) else {
            return []
        }

        return slot.exerciseOptions
            .filter { option in
                option.exerciseID != selectedExercise.selectedExerciseID && option.exercise.archivedAt == nil
            }
            .sorted { $0.position < $1.position }
    }

    var canModifySelectedExercise: Bool {
        guard session.status == .active,
              pendingSessionCreation == nil,
              let selectedExercise,
              selectedExercise.workoutTemplateSlotID != nil else {
            return false
        }

        return selectedExercise.workoutSessionSets.allSatisfy { $0.completionState == .pending }
    }

    func selectExercise(_ exercise: WorkoutSessionExercise) {
        selectedExerciseID = exercise.id
        prepareDraftForCurrentSet()
    }

    func incrementReps() {
        let currentValue = Int(repDraft) ?? 0
        repDraft = String(currentValue + 1)
    }

    func decrementReps() {
        let currentValue = Int(repDraft) ?? 0
        repDraft = String(max(currentValue - 1, 0))
    }

    func adjustLoad(by steps: Int) {
        let trimmedLoad = loadDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentValue = Double(trimmedLoad) ?? currentSet?.plannedLoadValue ?? 0
        let configuredStep = selectedExercise?.progressionIncrement ?? 0
        let step = configuredStep > 0 ? configuredStep : 1
        let nextValue = max(0, currentValue + (Double(steps) * step))
        loadDraft = nextValue.draftString
        errorMessage = nil
    }

    func dismissRest() {
        restEndsAt = nil
    }

    func saveCurrentSet(onSaved: () -> Void = {}) async -> Bool {
        guard session.status == .active else { return false }

        guard let exerciseIndex = selectedExerciseIndex,
              let setIndex = currentSetIndex,
              let actualReps = Int(repDraft),
              actualReps > 0 else {
            errorMessage = "Enter reps before saving."
            return false
        }

        errorMessage = nil

        var updatedSession = session
        let completedAt = now()
        var updatedSet = updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex]
        let actualLoad: Double?

        do {
            actualLoad = try actualLoadValue(plannedLoad: updatedSet.plannedLoadValue)
        } catch {
            errorMessage = "Enter a valid load."
            return false
        }
        let completedAtTimestamp = completedAt.apiTimestamp
        let completionState = completionState(actualReps: actualReps, targetRepMin: updatedSet.targetRepMin)
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: updatedSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: actualReps,
                actualLoadValue: actualLoad,
                completionState: completionState,
                completedAt: completedAtTimestamp,
                lockVersion: updatedSet.lockVersion
            )
        )
        let updatedPendingSetUpdates = pendingSetUpdates.upserting(pendingUpdate)
        let updatedSyncIssues = syncIssues.removing(setID: pendingUpdate.setID)

        updatedSet.actualReps = actualReps
        updatedSet.actualLoadValue = actualLoad
        updatedSet.completionState = completionState
        updatedSet.completedAt = completedAtTimestamp
        updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex] = updatedSet

        do {
            try store.save(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSetUpdates: updatedPendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: updatedSyncIssues
                )
            )
        } catch {
            errorMessage = "Could not save set."
            return false
        }

        session = updatedSession
        pendingSetUpdates = updatedPendingSetUpdates
        syncIssues = updatedSyncIssues
        restEndsAt = completedAt.addingTimeInterval(TimeInterval(updatedSession.exercises[exerciseIndex].restSeconds))
        prepareDraftForCurrentSet()
        onSaved()
        await retryPendingSync()

        return true
    }

    func finishWorkout() async -> Bool {
        guard session.status == .active else { return false }

        errorMessage = nil

        let finishedAt = now()
        let completedAtTimestamp = finishedAt.apiTimestamp
        let updatedSession = session.finishingIncompleteWorkout(completedAt: completedAtTimestamp)
        let pendingUpdate = PendingWorkoutSessionUpdate(
            sessionID: updatedSession.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: completedAtTimestamp,
                lockVersion: session.lockVersion
            )
        )

        do {
            try store.save(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSetUpdates: pendingSetUpdates,
                    pendingSessionUpdate: pendingUpdate,
                    syncIssues: syncIssues
                )
            )
        } catch {
            errorMessage = "Could not finish workout."
            return false
        }

        session = updatedSession
        pendingSessionUpdate = pendingUpdate
        prepareDraftForCurrentSet()
        await retryPendingSync()
        return true
    }

    func skipSelectedExercise() async -> Bool {
        guard session.status == .active,
              let exerciseIndex = selectedExerciseIndex else {
            return false
        }

        let pendingSetIndices = session.exercises[exerciseIndex].workoutSessionSets.indices.filter { index in
            session.exercises[exerciseIndex].workoutSessionSets[index].completionState == .pending
        }
        guard !pendingSetIndices.isEmpty else {
            errorMessage = "Exercise has no remaining sets."
            return false
        }

        var updatedSession = session
        var updatedPendingSetUpdates = pendingSetUpdates
        var updatedSyncIssues = syncIssues

        for setIndex in pendingSetIndices {
            let set = updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex]
            updatedPendingSetUpdates = updatedPendingSetUpdates.upserting(
                PendingWorkoutSessionSetUpdate(
                    setID: set.id,
                    payload: WorkoutSessionSetUpdatePayload(
                        actualReps: nil,
                        actualLoadValue: nil,
                        completionState: .notPerformed,
                        completedAt: nil,
                        lockVersion: set.lockVersion
                    )
                )
            )
            updatedSyncIssues = updatedSyncIssues.removing(setID: set.id)
            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].actualReps = nil
            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].actualLoadValue = nil
            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completionState = .notPerformed
            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completedAt = nil
        }

        updatedSession.exercises[exerciseIndex].status = updatedSession.exercises[exerciseIndex]
            .workoutSessionSets
            .contains { $0.completionState.isPerformed } ? .completed : .skipped

        do {
            try store.save(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSetUpdates: updatedPendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: updatedSyncIssues
                )
            )
        } catch {
            errorMessage = "Could not skip exercise."
            return false
        }

        session = updatedSession
        pendingSetUpdates = updatedPendingSetUpdates
        syncIssues = updatedSyncIssues
        restEndsAt = nil
        prepareDraftForCurrentSet()
        await retryPendingSync()
        return true
    }

    func cancelWorkout() async -> Bool {
        guard session.status == .active else {
            return false
        }

        errorMessage = nil
        let canceledAtTimestamp = now().apiTimestamp
        let updatedSession = session.cancelingWorkout(canceledAt: canceledAtTimestamp)
        let pendingUpdate = PendingWorkoutSessionUpdate(
            sessionID: updatedSession.id,
            payload: WorkoutSessionStatusPayload(
                status: .canceled,
                completedAt: nil,
                canceledAt: canceledAtTimestamp,
                lockVersion: session.lockVersion
            )
        )

        do {
            try store.save(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSetUpdates: pendingSetUpdates,
                    pendingSessionUpdate: pendingUpdate,
                    syncIssues: syncIssues
                )
            )
        } catch {
            errorMessage = "Could not cancel workout."
            return false
        }

        session = updatedSession
        pendingSessionUpdate = pendingUpdate
        restEndsAt = nil
        prepareDraftForCurrentSet()
        await retryPendingSync()
        return true
    }

    func substituteSelectedExercise(with option: WorkoutTemplateExerciseOption) async -> Bool {
        guard canModifySelectedExercise,
              let selectedExercise else {
            errorMessage = "Exercise cannot be changed after logging a set."
            return false
        }

        errorMessage = nil

        do {
            let updatedExercise = try await updateWorkoutSessionExercise(
                selectedExercise.id,
                WorkoutSessionExerciseUpdatePayload(
                    workoutTemplateExerciseOptionID: option.id,
                    lockVersion: selectedExercise.lockVersion
                )
            )
            let updatedSession = session.merging(updatedExercise)
            try store.save(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSetUpdates: pendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: syncIssues
                )
            )
            session = updatedSession
            prepareDraftForCurrentSet()
            return true
        } catch {
            errorMessage = "Could not swap exercise."
            return false
        }
    }

    func addAndSelectSubstitute(
        exerciseID: UUID,
        form: ExerciseFormState,
        startingLoadValue: Double?,
        progressionIncrement: Double?
    ) async -> Bool {
        guard canModifySelectedExercise,
              let workoutTemplateSlotID = selectedExercise?.workoutTemplateSlotID else {
            errorMessage = "Exercise cannot be changed after logging a set."
            return false
        }

        errorMessage = nil

        do {
            let option = try await createExerciseOption(
                WorkoutTemplateExerciseOptionCreatePayload(
                    workoutTemplateSlotID: workoutTemplateSlotID,
                    exerciseID: exerciseID,
                    exercise: form.payload(lockVersion: nil),
                    startingLoadValue: startingLoadValue,
                    progressionIncrement: progressionIncrement
                )
            )
            upsertExerciseOption(option, slotID: workoutTemplateSlotID)
            return await substituteSelectedExercise(with: option)
        } catch {
            errorMessage = "Could not add exercise."
            return false
        }
    }

    static func retryFinishedWorkouts(
        store: ActiveWorkoutStore,
        makeViewModel: (WorkoutSession, ActiveWorkoutStore) -> ActiveWorkoutViewModel = {
            ActiveWorkoutViewModel(session: $0, store: $1)
        }
    ) async throws {
        for state in try store.pendingWorkouts() {
            if Task.isCancelled || syncingSessionIDs.contains(state.session.id) { break }
            // Reopen by ID so a previous retry's acknowledgements are respected.
            let workout = makeViewModel(state.session, store)
            await workout.retryPendingSync()
            // Avoid waiting for a separate network timeout for every offline workout.
            if workout.connectionFailed { break }
        }
    }

    func retryPendingSync() async {
        let id = session.id
        guard Self.syncingSessionIDs.insert(id).inserted else { return }
        defer { Self.syncingSessionIDs.remove(id) }

        connectionFailed = false
        await retryPendingSessionCreation()

        guard pendingSessionCreation == nil else {
            return
        }

        await retryPendingSetUpdates()

        guard pendingSetUpdates.isEmpty else {
            return
        }

        guard syncIssues.isEmpty else {
            errorMessage = "Some set syncs need attention."
            return
        }

        await retryPendingSessionUpdate()
    }

    func retryPendingSessionCreation() async {
        guard let pendingSessionCreation else {
            return
        }

        do {
            let created = try await createWorkoutSession(pendingSessionCreation.payload)
            // A reopened workout can have newer local edits than this view model.
            guard try store.loadByID(session.id)?.session == session else { return }
            guard created.id == session.id else {
                throw ActiveWorkoutSyncError.conflict(statusCode: 409)
            }
            try store.save(
                ActiveWorkoutState(
                    session: session,
                    workoutTemplate: workoutTemplate,
                    pendingSetUpdates: pendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: syncIssues
                )
            )
            self.pendingSessionCreation = nil
            errorMessage = nil
        } catch {
            connectionFailed = error is URLError
            if error.isNonRetryableSyncFailure || error.workoutSessionStatusCode == 404 {
                markSessionSyncIssue()
                errorMessage = "Workout start sync needs attention."
            } else {
                errorMessage = "Workout saved locally. Start sync pending."
            }
        }
    }

    func retryPendingSetUpdates() async {
        guard !pendingSetUpdates.isEmpty else {
            return
        }

        var attempted = Set<UUID>()
        var hadTransientFailure = false

        // A set or a finish can be saved while an earlier request is in flight.
        while let pendingUpdate = pendingSetUpdates.first(where: { !attempted.contains($0.setID) }) {
            attempted.insert(pendingUpdate.setID)
            do {
                let syncedSet = try await syncPendingSetUpdate(pendingUpdate)
                guard try store.loadByID(session.id)?.session == session else { return }
                guard syncedSet.id == pendingUpdate.setID else {
                    throw ActiveWorkoutSyncError.setMissingFromServer
                }
                let nextRemainingUpdates = pendingSetUpdates.filter { $0.setID != pendingUpdate.setID }
                let nextSyncIssues = syncIssues.removing(setID: pendingUpdate.setID)
                let updatedSession = session.merging(syncedSet)

                try store.save(
                    ActiveWorkoutState(
                        session: updatedSession,
                        workoutTemplate: workoutTemplate,
                        pendingSessionCreation: pendingSessionCreation,
                        pendingSetUpdates: nextRemainingUpdates,
                        pendingSessionUpdate: pendingSessionUpdate,
                        syncIssues: nextSyncIssues
                    )
                )
                session = updatedSession
                pendingSetUpdates = nextRemainingUpdates
                syncIssues = nextSyncIssues
            } catch {
                if error.isNonRetryableSyncFailure {
                    let nextRemainingUpdates = pendingSetUpdates.filter { $0.setID != pendingUpdate.setID }
                    let nextSyncIssues = syncIssues.upserting(
                        WorkoutSessionSetSyncIssue(
                            setID: pendingUpdate.setID,
                            payload: pendingUpdate.payload,
                            statusCode: error.workoutSessionStatusCode
                        )
                    )

                    do {
                        guard try store.loadByID(session.id)?.session == session else { return }
                        try store.save(
                            ActiveWorkoutState(
                                session: session,
                                workoutTemplate: workoutTemplate,
                                pendingSessionCreation: pendingSessionCreation,
                                pendingSetUpdates: nextRemainingUpdates,
                                pendingSessionUpdate: pendingSessionUpdate,
                                syncIssues: nextSyncIssues
                            )
                        )
                        pendingSetUpdates = nextRemainingUpdates
                        syncIssues = nextSyncIssues
                    } catch {
                        hadTransientFailure = true
                    }
                } else {
                    hadTransientFailure = true
                    if error is URLError {
                        connectionFailed = true
                        break
                    }
                }
            }
        }

        if !syncIssues.isEmpty {
            errorMessage = "Some set syncs need attention."
        } else if hadTransientFailure {
            errorMessage = "Set saved locally. Sync pending."
        } else {
            errorMessage = nil
        }
    }

    func retryPendingSessionUpdate() async {
        guard let pendingSessionUpdate, pendingSessionCreation == nil,
              pendingSetUpdates.isEmpty, syncIssues.isEmpty else {
            return
        }

        do {
            let syncedSession = try await syncPendingSessionUpdate(pendingSessionUpdate)
            guard syncedSession.id == session.id, syncedSession.matches(pendingSessionUpdate.payload) else {
                throw ActiveWorkoutStatusSyncError.needsAttention
            }
            try store.remove(session.id)
            session = syncedSession
            self.pendingSessionUpdate = nil
            prepareDraftForCurrentSet()
            errorMessage = nil
        } catch ActiveWorkoutStatusSyncError.needsAttention {
            markSessionSyncIssue()
            errorMessage = "Workout \(pendingSessionUpdate.payload.actionName) sync needs attention."
        } catch {
            connectionFailed = error is URLError
            errorMessage = "Workout saved locally. \(pendingSessionUpdate.payload.actionName.capitalized) sync pending."
        }
    }

    private func markSessionSyncIssue() {
        guard var state = try? store.loadByID(session.id), !state.sessionSyncNeedsAttention else { return }
        state.sessionSyncNeedsAttention = true
        try? store.save(state)
    }

    private var selectedExerciseIndex: Int? {
        guard let selectedExerciseID else {
            return nil
        }

        return session.exercises.firstIndex { $0.id == selectedExerciseID }
    }

    private var currentSetIndex: Int? {
        guard let selectedExerciseIndex else {
            return nil
        }

        let currentPendingSet = session.exercises[selectedExerciseIndex]
            .workoutSessionSets
            .sortedByPosition
            .first { $0.completionState == .pending }

        guard let currentPendingSet else {
            return nil
        }

        return session.exercises[selectedExerciseIndex].workoutSessionSets.firstIndex { $0.id == currentPendingSet.id }
    }

    private func completionState(actualReps: Int, targetRepMin: Int) -> WorkoutSessionSetCompletionState {
        actualReps >= targetRepMin ? .completed : .attemptedButTargetNotMet
    }

    private func refreshPendingSyncCount() {
        pendingSyncCount = pendingSetUpdates.count +
            (pendingSessionCreation == nil ? 0 : 1) +
            (pendingSessionUpdate == nil ? 0 : 1)
    }

    private func syncPendingSetUpdate(_ pendingUpdate: PendingWorkoutSessionSetUpdate) async throws -> WorkoutSessionSet {
        do {
            return try await updateWorkoutSessionSet(pendingUpdate.setID, pendingUpdate.payload)
        } catch let error as WorkoutSessionAPIError where error.isStaleConflict {
            let refreshedSession = try await getWorkoutSession(session.id)

            guard let refreshedSet = refreshedSession.set(id: pendingUpdate.setID) else {
                throw ActiveWorkoutSyncError.setMissingFromServer
            }

            if refreshedSet.matches(pendingUpdate.payload) {
                return refreshedSet
            }

            guard refreshedSet.canAcceptPendingSync else {
                throw ActiveWorkoutSyncError.conflict(statusCode: 409)
            }

            var refreshedPayload = pendingUpdate.payload
            refreshedPayload.lockVersion = refreshedSet.lockVersion

            return try await updateWorkoutSessionSet(pendingUpdate.setID, refreshedPayload)
        }
    }

    private func syncPendingSessionUpdate(_ pendingUpdate: PendingWorkoutSessionUpdate) async throws -> WorkoutSession {
        do {
            return try await updateWorkoutSession(
                pendingUpdate.sessionID,
                pendingUpdate.payload
            )
        } catch let error as WorkoutSessionAPIError where error.isStaleConflict ||
            (pendingUpdate.payload.status == .canceled && error == .requestFailed(statusCode: 422)) {
            // Rails rejects canceling an already canceled workout if we lost its reply.
            let refreshedSession = try await getWorkoutSession(pendingUpdate.sessionID)

            guard refreshedSession.matches(pendingUpdate.payload) else {
                throw ActiveWorkoutStatusSyncError.needsAttention
            }

            return refreshedSession
        } catch {
            if error.isNonRetryableSyncFailure {
                throw ActiveWorkoutStatusSyncError.needsAttention
            }

            throw error
        }
    }

    private func pendingPrescription(in exercises: [WorkoutSessionExercise]) -> UpcomingSetPrescription? {
        for exercise in exercises {
            guard let set = exercise.workoutSessionSets.sortedByPosition.first(where: { $0.completionState == .pending }) else {
                continue
            }
            return UpcomingSetPrescription(
                exerciseName: exercise.selectedExercise.name,
                showsExerciseName: true,
                setPosition: set.position,
                setCount: exercise.workoutSessionSets.count,
                plannedLoadValue: set.plannedLoadValue,
                loadType: exercise.selectedExercise.loadType,
                targetRepMin: set.targetRepMin,
                targetRepMax: set.targetRepMax
            )
        }
        return nil
    }

    private func prepareDraftForCurrentSet() {
        guard let currentSet else {
            repDraft = ""
            loadDraft = ""
            return
        }

        repDraft = String(currentSet.actualReps ?? currentSet.targetRepMax)
        loadDraft = currentSet.actualLoadValue?.draftString ?? currentSet.plannedLoadValue?.draftString ?? ""
    }

    private func actualLoadValue(plannedLoad: Double?) throws -> Double? {
        let trimmedLoad = loadDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedLoad.isEmpty else {
            return plannedLoad
        }

        guard let load = Double(trimmedLoad), load >= 0 else {
            throw ActiveWorkoutValidationError.invalidLoad
        }

        return load
    }

    private func upsertExerciseOption(_ option: WorkoutTemplateExerciseOption, slotID: UUID) {
        guard var template = workoutTemplate,
              let slotIndex = template.slots.firstIndex(where: { $0.id == slotID }) else {
            return
        }

        if let optionIndex = template.slots[slotIndex].exerciseOptions.firstIndex(where: { $0.id == option.id }) {
            template.slots[slotIndex].exerciseOptions[optionIndex] = option
        } else {
            template.slots[slotIndex].exerciseOptions.append(option)
        }

        workoutTemplate = template
    }
}

struct UpcomingSetPrescription: Equatable {
    var exerciseName: String
    var showsExerciseName: Bool
    var setPosition: Int
    var setCount: Int
    var plannedLoadValue: Double?
    var loadType: LoadType
    var targetRepMin: Int
    var targetRepMax: Int
}

private enum ActiveWorkoutValidationError: Error {
    case invalidLoad
}

private enum ActiveWorkoutSyncError: Error {
    case conflict(statusCode: Int)
    case setMissingFromServer
}

private enum ActiveWorkoutStatusSyncError: Error {
    case needsAttention
}

private extension Error {
    var workoutSessionStatusCode: Int? {
        if let error = self as? ActiveWorkoutSyncError {
            return error.statusCode
        }

        guard let error = self as? WorkoutSessionAPIError,
              case let .requestFailed(statusCode) = error else {
            return nil
        }

        return statusCode
    }

    var isNonRetryableSyncFailure: Bool {
        if self is ActiveWorkoutSyncError {
            return true
        }

        guard let statusCode = workoutSessionStatusCode else {
            return false
        }

        return statusCode == 409 || statusCode == 422
    }
}

private extension ActiveWorkoutSyncError {
    var statusCode: Int? {
        switch self {
        case let .conflict(statusCode):
            statusCode
        case .setMissingFromServer:
            nil
        }
    }
}

private extension WorkoutSessionAPIError {
    var isStaleConflict: Bool {
        self == .requestFailed(statusCode: 409)
    }
}

private extension WorkoutSession {
    func set(id: UUID) -> WorkoutSessionSet? {
        for exercise in exercises {
            if let set = exercise.workoutSessionSets.first(where: { $0.id == id }) {
                return set
            }
        }

        return nil
    }

    func merging(_ syncedSet: WorkoutSessionSet) -> WorkoutSession {
        var updatedSession = self

        for exerciseIndex in updatedSession.exercises.indices {
            guard let setIndex = updatedSession.exercises[exerciseIndex].workoutSessionSets.firstIndex(where: { $0.id == syncedSet.id }) else {
                continue
            }

            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex] = syncedSet
            return updatedSession
        }

        return updatedSession
    }

    func merging(_ syncedExercise: WorkoutSessionExercise) -> WorkoutSession {
        var updatedSession = self

        guard let exerciseIndex = updatedSession.exercises.firstIndex(where: { $0.id == syncedExercise.id }) else {
            return updatedSession
        }

        updatedSession.exercises[exerciseIndex] = syncedExercise
        return updatedSession
    }

    func finishingIncompleteWorkout(completedAt: String) -> WorkoutSession {
        var updatedSession = self
        updatedSession.status = .completed
        updatedSession.completedAt = completedAt
        updatedSession.canceledAt = nil

        for exerciseIndex in updatedSession.exercises.indices {
            for setIndex in updatedSession.exercises[exerciseIndex].workoutSessionSets.indices {
                guard updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completionState == .pending else {
                    continue
                }

                updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].actualReps = nil
                updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].actualLoadValue = nil
                updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completionState = .notPerformed
                updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completedAt = nil
            }

            updatedSession.exercises[exerciseIndex].status = updatedSession.exercises[exerciseIndex].workoutSessionSets.contains { $0.completionState.isPerformed } ? .completed : .skipped
        }

        return updatedSession
    }

    func cancelingWorkout(canceledAt: String) -> WorkoutSession {
        var updatedSession = self
        updatedSession.status = .canceled
        updatedSession.completedAt = nil
        updatedSession.canceledAt = canceledAt
        return updatedSession
    }

    func matches(_ payload: WorkoutSessionStatusPayload) -> Bool {
        status == payload.status &&
            completedAt == payload.completedAt &&
            canceledAt == payload.canceledAt
    }
}

private extension WorkoutSessionStatusPayload {
    var actionName: String {
        status == .canceled ? "cancel" : "finish"
    }
}

private extension WorkoutSessionSet {
    var canAcceptPendingSync: Bool {
        completionState == .pending &&
            actualReps == nil &&
            actualLoadValue == nil &&
            completedAt == nil
    }

    func matches(_ payload: WorkoutSessionSetUpdatePayload) -> Bool {
        actualReps == payload.actualReps &&
            actualLoadValue == payload.actualLoadValue &&
            completionState == payload.completionState &&
            completedAt == payload.completedAt
    }
}

private extension Array where Element == WorkoutSessionExercise {
    var sortedByPosition: [WorkoutSessionExercise] {
        sorted { $0.position < $1.position }
    }
}

private extension Array where Element == WorkoutSessionSet {
    var sortedByPosition: [WorkoutSessionSet] {
        sorted { $0.position < $1.position }
    }
}

private extension Array where Element == PendingWorkoutSessionSetUpdate {
    func upserting(_ update: PendingWorkoutSessionSetUpdate) -> [PendingWorkoutSessionSetUpdate] {
        var updates = self

        if let index = updates.firstIndex(where: { $0.setID == update.setID }) {
            updates[index] = update
        } else {
            updates.append(update)
        }

        return updates
    }

    func removing(setID: UUID) -> [PendingWorkoutSessionSetUpdate] {
        filter { $0.setID != setID }
    }
}

private extension Array where Element == WorkoutSessionSetSyncIssue {
    func upserting(_ issue: WorkoutSessionSetSyncIssue) -> [WorkoutSessionSetSyncIssue] {
        var issues = self

        if let index = issues.firstIndex(where: { $0.setID == issue.setID }) {
            issues[index] = issue
        } else {
            issues.append(issue)
        }

        return issues
    }

    func removing(setID: UUID) -> [WorkoutSessionSetSyncIssue] {
        filter { $0.setID != setID }
    }
}

private extension Double {
    var draftString: String {
        let rounded = (self * 100).rounded() / 100
        if rounded.rounded() == rounded {
            return String(Int(rounded))
        }

        var text = String(format: "%.2f", rounded)
        while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) {
            text.removeLast()
        }
        return text
    }
}
