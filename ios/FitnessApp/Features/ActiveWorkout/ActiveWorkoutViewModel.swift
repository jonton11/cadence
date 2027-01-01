import Foundation

@MainActor
final class ActiveWorkoutViewModel: ObservableObject {
    @Published private(set) var session: WorkoutSession
    @Published private(set) var workoutTemplate: WorkoutTemplate?
    @Published private(set) var selectedExerciseID: UUID?
    @Published private(set) var definitions: [UUID: Exercise] = [:]
    @Published var errorMessage: String?
    @Published private var rest: WorkoutRest?
    var restEndsAt: Date? { rest?.endsAt }
    @Published private(set) var pendingSyncCount = 0
    @Published private(set) var syncIssueCount = 0

    // An in-flight finish and a refresh can both see the same persisted workout.
    private static var syncingSessionIDs = Set<UUID>()
    private var connectionFailed = false
    private var uploadingSet: PendingWorkoutSessionSetUpdate?
    private let store: ActiveWorkoutStore
    private let createWorkoutSession: (WorkoutSessionCreatePayload) async throws -> WorkoutSession
    private let getWorkoutSession: (UUID) async throws -> WorkoutSession
    private let updateWorkoutSession: (UUID, WorkoutSessionStatusPayload) async throws -> WorkoutSession
    private let updateWorkoutSessionExercise: (UUID, WorkoutSessionExerciseUpdatePayload) async throws -> WorkoutSessionExercise
    private let updateWorkoutSessionSet: (UUID, WorkoutSessionSetUpdatePayload) async throws -> WorkoutSessionSet
    private let createExerciseOption: (WorkoutTemplateExerciseOptionCreatePayload) async throws -> WorkoutTemplateExerciseOption
    private let library: LibrarySync
    private let now: () -> Date
    private var pendingSessionCreation: PendingWorkoutSessionCreation? {
        didSet {
            refreshPendingSyncCount()
        }
    }
    private var pendingSwapIDs = Set<UUID>() {
        didSet { refreshPendingSyncCount() }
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
        library: LibrarySync = .shared,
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
        self.library = library
        self.now = now

        if let state = try? store.loadByID(session.id) {
            self.session = state.session
            self.workoutTemplate = state.workoutTemplate ?? workoutTemplate
            pendingSessionCreation = state.pendingSessionCreation
            pendingSwapIDs = state.pendingSwapIDs
            pendingSetUpdates = state.pendingSetUpdates
            pendingSessionUpdate = state.pendingSessionUpdate
            refreshPendingSyncCount()
            syncIssues = state.syncIssues
            syncIssueCount = state.syncIssues.count
        } else {
            self.session = session
        }

        rest = store.rest(for: self.session, at: now())
        selectedExerciseID = self.session.exercises.sortedByPosition.first?.id
        if self.session.status == .active, let records = try? library.snapshot().exercises {
            let ids = Set(self.session.exercises.map(\.selectedExerciseID))
            for record in records where ids.contains(record.id) { definitions[record.id] = record }
        }
    }

    var selectedExercise: WorkoutSessionExercise? {
        guard let selectedExerciseID else {
            return nil
        }

        return session.exercises.first { $0.id == selectedExerciseID }
    }

    var isSessionComplete: Bool {
        session.exercises.allSatisfy { exercise in
            exercise.workoutSessionSets.allSatisfy { $0.completionState != .pending }
        }
    }

    func substitutionOptions(from exercises: [Exercise]) -> [WorkoutTemplateExerciseOption] {
        guard let selectedExercise, let slotID = selectedExercise.workoutTemplateSlotID,
              let slot = workoutTemplate?.slots.first(where: { $0.id == slotID }) else { return [] }
        // The active session snapshot may predate an archive or restore.
        return slot.exerciseOptions.compactMap { option -> WorkoutTemplateExerciseOption? in
            guard option.exerciseID != selectedExercise.selectedExerciseID else { return nil }
            var current = option
            if let row = exercises.first(where: { $0.id == option.exerciseID }) {
                current.exercise.archivedAt = row.archivedAt
            }
            return current.exercise.archivedAt == nil ? current : nil
        }.sorted { $0.position < $1.position }
    }

    func libraryChoices(from exercises: [Exercise]) -> [Exercise] {
        let excluded = Set(substitutionOptions(from: exercises).map(\.exerciseID))
        return exercises.filter {
            $0.archivedAt == nil && $0.id != selectedExercise?.selectedExerciseID && !excluded.contains($0.id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var canModifySelectedExercise: Bool {
        guard let selectedExercise else { return false }
        return canModify(selectedExercise)
    }

    func canModify(_ selectedExercise: WorkoutSessionExercise) -> Bool {
        guard session.status == .active,
              selectedExercise.workoutTemplateSlotID != nil else {
            return false
        }

        return selectedExercise.workoutSessionSets.allSatisfy { $0.completionState == .pending }
    }

    func selectExercise(_ exercise: WorkoutSessionExercise) {
        selectedExerciseID = exercise.id
    }

    struct ExerciseEdit: Identifiable {
        let id: UUID
        let original: Exercise
        let conflict: Exercise?
        let canChangeUnit: Bool
    }

    func editDetails(for row: WorkoutSessionExercise) -> ExerciseEdit? {
        guard let state = try? library.snapshot(),
              let record = state.exercises.first(where: { $0.id == row.selectedExerciseID && $0.archivedAt == nil }) else {
            errorMessage = "Refresh Exercises when connected to load the full exercise details."
            return nil
        }
        let conflict = state.exerciseChanges?.first { $0.exercise.id == record.id }?.conflict
        return ExerciseEdit(id: row.id, original: record, conflict: conflict, canChangeUnit: canModify(row))
    }

    func saveExercise(_ form: ExerciseFormState, edit: ExerciseEdit) -> Bool {
        do {
            let original = edit.original
            guard session.status == .active,
                  let row = session.exercises.first(where: { $0.id == edit.id && $0.selectedExerciseID == original.id }),
                  let current = try library.snapshot().exercises.first(where: { $0.id == original.id }),
                  current.archivedAt == nil, ExerciseFormState(exercise: current) == ExerciseFormState(exercise: original),
                  var state = try store.loadByID(session.id), state.session == session else { return false }

            var summary = current.summary
            summary.name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
            summary.primaryMuscleGroup = form.primaryMuscleGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            summary.loadType = form.loadType
            state.workoutTemplate?.apply(summary)
            // An exercise has one unit across all of its sets. Reuse the pending
            // swap path, leaving the original start request and logged rows intact.
            if form.loadType != original.loadType, canModify(row) {
                for entry in session.exercises where entry.selectedExerciseID == original.id &&
                    entry.selectedExercise.loadType != form.loadType && canModify(entry) {
                    var updated = entry
                    updated.selectedExercise.loadType = form.loadType
                    updated.selectedExercise.name = summary.name
                    updated.plannedWorkingLoadValue = nil
                    updated.progressionIncrement = nil
                    for i in updated.workoutSessionSets.indices {
                        updated.workoutSessionSets[i].plannedLoadValue = nil
                    }
                    state.queueReplacement(updated)
                }
            }
            definitions[current.id] = try library.save(form, editing: current, resolving: edit.conflict, with: state)
            session = state.session
            workoutTemplate = state.workoutTemplate
            pendingSwapIDs = state.pendingSwapIDs
            pendingSetUpdates = state.pendingSetUpdates
            errorMessage = nil
            Task {
                if pendingSessionCreation == nil { await library.retry() }
                await retryPendingSync()
            }
            return true
        } catch {
            return false
        }
    }

    func dismissRest() {
        guard let rest else { return }
        do {
            try store.dismissRest(rest)
            self.rest = nil
        } catch {
            errorMessage = "Could not end rest. Try again."
        }
    }

    func record(set: WorkoutSessionSet, exerciseID: UUID, reps actualReps: Int, load actualLoad: Double?) -> Bool {
        guard actualReps >= 0, actualReps <= Int32.max else {
            errorMessage = "Enter reps before saving."
            return false
        }
        if let actualLoad, !actualLoad.isFinite || !(0...99_999_999.99).contains(actualLoad) {
            errorMessage = "Enter a valid load."
            return false
        }
        return saveResult(set: set, exerciseID: exerciseID, reps: actualReps, load: actualLoad)
    }

    func clearSet(_ set: WorkoutSessionSet, exerciseID: UUID) -> Bool {
        guard set.completionState.isPerformed else {
            errorMessage = "Only logged sets can be cleared."
            return false
        }
        return saveResult(set: set, exerciseID: exerciseID, reps: nil, load: nil)
    }

    // A blank result restores the prescription. Skipping is a separate decision.
    private func saveResult(set: WorkoutSessionSet, exerciseID: UUID, reps: Int?, load: Double?) -> Bool {
        guard session.status == .active,
              let exerciseIndex = session.exercises.firstIndex(where: { $0.id == exerciseID }),
              let setIndex = session.exercises[exerciseIndex].workoutSessionSets.firstIndex(where: { $0.id == set.id }),
              set.completionState != .notPerformed else {
            errorMessage = "This set changed. Reopen it to continue."
            return false
        }
        // The open sheet may predate an acknowledgement, but must never overwrite a different result.
        let current = session.exercises[exerciseIndex].workoutSessionSets[setIndex]
        var expected = set
        expected.lockVersion = current.lockVersion
        expected.updatedAt = current.updatedAt
        guard current == expected else {
            errorMessage = "This set changed. Reopen it to continue."
            return false
        }
        errorMessage = nil
        var updatedSession = session
        let loggedAt = now()
        var updatedSet = current
        updatedSet.actualReps = reps
        updatedSet.actualLoadValue = load
        updatedSet.completionState = reps.map { completionState(actualReps: $0, targetRepMin: current.targetRepMin) } ?? .pending
        updatedSet.completedAt = reps == nil ? nil : current.completedAt ?? loggedAt.apiTimestamp
        updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex] = updatedSet
        if reps == nil { updatedSession.exercises[exerciseIndex].status = .pending }

        let updatedPendingSetUpdates = pendingSetUpdates.upserting(queuedResult(for: updatedSet))
        let updatedSyncIssues = syncIssues.removing(setID: set.id)

        var nextRest = rest
        if set.completionState == .pending {
            let seconds = updatedSession.exercises[exerciseIndex].restSeconds
            nextRest = seconds > 0 ? WorkoutRest(sessionID: session.id, setID: set.id,
                endsAt: loggedAt.addingTimeInterval(TimeInterval(seconds))) : nil
        } else if reps == nil, rest?.setID == set.id {
            nextRest = nil
        }

        do {
            try store.saveResult(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSwapIDs: pendingSwapIDs,
                    pendingSetUpdates: updatedPendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: updatedSyncIssues
                ), rest: nextRest
            )
        } catch {
            errorMessage = "Could not save set."
            return false
        }

        session = updatedSession
        pendingSetUpdates = updatedPendingSetUpdates
        syncIssues = updatedSyncIssues
        selectedExerciseID = exerciseID
        rest = nextRest
        return true
    }

    private func queuedResult(for set: WorkoutSessionSet) -> PendingWorkoutSessionSetUpdate {
        let previous = pendingSetUpdates.first { $0.setID == set.id }
        return PendingWorkoutSessionSetUpdate(
            setID: set.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: set.actualReps, actualLoadValue: set.actualLoadValue,
                completionState: set.completionState, completedAt: set.completedAt, lockVersion: set.lockVersion
            ),
            supersededPayload: uploadingSet?.setID == set.id
                ? uploadingSet?.payload
                : previous?.supersededPayload ?? previous?.payload,
            clearBeforeSwap: previous?.clearBeforeSwap
        )
    }

    func finishWorkout() async -> Bool {
        guard session.status == .active else { return false }

        errorMessage = nil

        let finishedAt = now()
        let completedAtTimestamp = finishedAt.apiTimestamp
        let updatedSession = session.finishingIncompleteWorkout(completedAt: completedAtTimestamp)
        // A queued clear becomes a skip when finishing early, even if its reply arrives late.
        let finalSetUpdates = pendingSetUpdates.map { update in
            guard update.payload.completionState == .pending,
                  let skipped = updatedSession.set(id: update.setID) else { return update }
            return queuedResult(for: skipped)
        }
        let pendingUpdate = PendingWorkoutSessionUpdate(
            sessionID: updatedSession.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: completedAtTimestamp,
                lockVersion: session.lockVersion
            )
        )

        do {
            try store.finish(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSwapIDs: pendingSwapIDs,
                    pendingSetUpdates: finalSetUpdates,
                    pendingSessionUpdate: pendingUpdate,
                    syncIssues: syncIssues
                )
            )
        } catch {
            errorMessage = "Could not finish workout."
            return false
        }

        session = updatedSession
        pendingSetUpdates = finalSetUpdates
        pendingSessionUpdate = pendingUpdate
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
            var set = updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex]
            set.actualReps = nil
            set.actualLoadValue = nil
            set.completedAt = nil
            set.completionState = .notPerformed
            updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex] = set
            updatedPendingSetUpdates = updatedPendingSetUpdates.upserting(queuedResult(for: set))
            updatedSyncIssues = updatedSyncIssues.removing(setID: set.id)
        }

        updatedSession.exercises[exerciseIndex].status = updatedSession.exercises[exerciseIndex]
            .workoutSessionSets
            .contains { $0.completionState.isPerformed } ? .completed : .skipped

        do {
            try store.saveResult(
                ActiveWorkoutState(
                    session: updatedSession,
                    workoutTemplate: workoutTemplate,
                    pendingSessionCreation: pendingSessionCreation,
                    pendingSwapIDs: pendingSwapIDs,
                    pendingSetUpdates: updatedPendingSetUpdates,
                    pendingSessionUpdate: pendingSessionUpdate,
                    syncIssues: updatedSyncIssues
                ), rest: nil
            )
        } catch {
            errorMessage = "Could not skip exercise."
            return false
        }

        session = updatedSession
        pendingSetUpdates = updatedPendingSetUpdates
        syncIssues = updatedSyncIssues
        rest = nil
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
                    pendingSwapIDs: pendingSwapIDs,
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
        dismissRest()
        await retryPendingSync()
        return true
    }

    // Save the choice before any network work. The original create payload stays
    // immutable because Rails may already have accepted it before a disconnect.
    func queueSwap(to exercise: TemplateExerciseSummary, option: WorkoutTemplateExerciseOption? = nil,
                   startingLoad: Double? = nil, increment: Double? = nil) -> Bool {
        let exercises = (try? library.snapshot().exercises) ?? []
        guard let current = selectedExercise, canModify(current),
              current.selectedExerciseID != exercise.id, exercise.archivedAt == nil,
              exercises.first(where: { $0.id == exercise.id })?.archivedAt == nil,
              option.map({ $0.exerciseID == exercise.id && substitutionOptions(from: exercises).contains($0) }) ?? true else {
            errorMessage = "Swap before logging the first set."
            return false
        }
        var replacement = current
        replacement.selectedExerciseID = exercise.id
        replacement.selectedExercise = WorkoutSessionExerciseSummary(
            id: exercise.id, name: exercise.name, loadType: exercise.loadType
        )
        replacement.workoutTemplateExerciseOptionID = option?.id
        replacement.plannedWorkingLoadValue = option?.plannedWorkingLoadValue ?? startingLoad
        replacement.progressionIncrement = option?.progressionIncrement ?? increment
        for index in replacement.workoutSessionSets.indices {
            let set = replacement.workoutSessionSets[index]
            let plan = option?.plannedSessionSets?.first {
                $0.workoutTemplateSetPrescriptionID == set.workoutTemplateSetPrescriptionID
            }
            // Never carry a different exercise's working weight into a library swap.
            replacement.workoutSessionSets[index].plannedLoadValue = plan?.plannedLoadValue ?? (set.setType == .working ? startingLoad : nil)
        }
        var state = ActiveWorkoutState(
            session: session, workoutTemplate: workoutTemplate,
            pendingSessionCreation: pendingSessionCreation, pendingSwapIDs: pendingSwapIDs,
            pendingSetUpdates: pendingSetUpdates, pendingSessionUpdate: pendingSessionUpdate, syncIssues: syncIssues
        )
        state.queueReplacement(replacement)
        do {
            try store.save(state)
        } catch {
            errorMessage = "Could not save the swap. Try again."
            return false
        }
        errorMessage = nil
        session = state.session
        pendingSwapIDs = state.pendingSwapIDs
        pendingSetUpdates = state.pendingSetUpdates
        if let record = try? library.snapshot().exercises.first(where: { $0.id == exercise.id }) {
            definitions[exercise.id] = record
        }
        return true
    }

    func addAndSelectSubstitute(
        exerciseID: UUID,
        form: ExerciseFormState,
        startingLoadValue: Double?,
        progressionIncrement: Double?
    ) async -> Bool {
        guard canModifySelectedExercise, selectedExercise?.workoutTemplateSlotID != nil else { return false }
        do {
            let exercise = try library.save(form, id: exerciseID)
            guard queueSwap(to: exercise.summary, startingLoad: startingLoadValue,
                            increment: progressionIncrement) else { return false }
            Task { await retryPendingSync() }
            return true
        } catch {
            errorMessage = "Could not save exercise on this iPhone."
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

        repeat {
            while let id = pendingSwapIDs.first {
                guard let exercise = session.exercises.first(where: { $0.id == id }) else {
                    markSessionSyncIssue()
                    return
                }
                do {
                    try await syncSwap(exercise)
                } catch {
                    connectionFailed = error is URLError
                    if error.isNonRetryableSyncFailure || error.workoutSessionStatusCode == 404 {
                        markSessionSyncIssue()
                        errorMessage = "Exercise swap needs attention."
                    } else if !connectionFailed && !(error is CancellationError) {
                        errorMessage = "Swap saved locally. Sync pending."
                    }
                    return
                }
            }
            await retryPendingSetUpdates()
        } while !pendingSwapIDs.isEmpty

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
            let state = try library.snapshot()
            if state.planChanges?.isEmpty == false || state.exerciseChanges?.isEmpty == false {
                await library.retry()
                let current = try library.snapshot()
                let dependencies = Set(session.exercises.map(\.selectedExerciseID))
                if current.exerciseChanges?.contains(where: { $0.isNew && dependencies.contains($0.exercise.id) }) == true {
                    return
                }
                // Start the older snapshot first when a later plan edit is
                // deliberately waiting for this workout's swap references.
                if let edit = current.planChanges?.first(where: { $0.edits(session.workoutTemplateID) }) {
                    guard let saved = try store.loadByID(session.id), edit.waitsForSwaps(in: saved) else { return }
                }
            }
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
                    pendingSwapIDs: pendingSwapIDs,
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
                errorMessage = connectionFailed ? nil : "Workout saved locally. Start sync pending."
            }
        }
    }

    // The server accepts a swap only before it receives any sets for the slot.
    private func syncSwap(_ desired: WorkoutSessionExercise) async throws {
        guard let slotID = desired.workoutTemplateSlotID else { throw ActiveWorkoutSyncError.setMissingFromServer }
        // A restored alternative can already have an option ID. Wait for
        // the restore even when there is no new association to upload.
        func pendingRestore() throws -> Bool {
            try library.snapshot().exerciseChanges?.contains {
                $0.exercise.id == desired.selectedExerciseID && $0.archiveOnly == true && $0.exercise.archivedAt == nil
            } == true
        }
        if try pendingRestore() {
            await library.retry()
            if try pendingRestore() { throw URLError(.notConnectedToInternet) }
        }
        let optionID: UUID
        if let id = desired.workoutTemplateExerciseOptionID {
            optionID = id
        } else {
            // Rails finds or creates this association by slot and exercise, so a lost
            // response is safe to retry. A new exercise must reach Rails before the swap.
            await library.retry()
            if try library.snapshot().exerciseChanges?.contains(where: {
                $0.exercise.id == desired.selectedExerciseID && $0.isNew
            }) == true { throw URLError(.notConnectedToInternet) }
            let option = try await createExerciseOption(WorkoutTemplateExerciseOptionCreatePayload(
                workoutTemplateSlotID: slotID, exerciseID: desired.selectedExerciseID,
                exercise: nil, startingLoadValue: desired.plannedWorkingLoadValue,
                progressionIncrement: desired.progressionIncrement
            ))
            guard option.exerciseID == desired.selectedExerciseID else { throw ActiveWorkoutSyncError.conflict(statusCode: 409) }
            optionID = option.id
            upsertExerciseOption(option, slotID: slotID)
        }

        // Offline, a cleared slot can already have new reps for its replacement.
        // Send only the original clear first. The swap supplies the new set versions.
        let setIDs = Set(desired.workoutSessionSets.map(\.id))
        for var update in pendingSetUpdates where update.clearBeforeSwap == true && setIDs.contains(update.setID) {
            update.payload = WorkoutSessionSetUpdatePayload(
                actualReps: nil, actualLoadValue: nil, completionState: .pending,
                completedAt: nil, lockVersion: update.payload.lockVersion
            )
            let cleared = try await syncPendingSetUpdate(update)
            guard cleared.id == update.setID, cleared.canAcceptPendingSync else {
                throw ActiveWorkoutSyncError.conflict(statusCode: 409)
            }
        }

        let server: WorkoutSessionExercise
        do {
            server = try await updateWorkoutSessionExercise(desired.id, WorkoutSessionExerciseUpdatePayload(
                workoutTemplateExerciseOptionID: optionID, lockVersion: desired.lockVersion,
                selectedExerciseLoadType: desired.selectedExercise.loadType
            ))
        } catch let error as WorkoutSessionAPIError where error.isStaleConflict {
            // The server might already have accepted this exact swap.
            let remote = try await getWorkoutSession(session.id)
            guard remote.status == .active, let row = remote.exercises.first(where: { $0.id == desired.id }) else {
                throw error
            }
            server = row
        }

        guard server.id == desired.id, server.selectedExerciseID == desired.selectedExerciseID,
              server.selectedExercise.loadType == desired.selectedExercise.loadType,
              server.workoutTemplateExerciseOptionID == optionID,
              server.workoutSessionSets.allSatisfy({ $0.completionState == .pending }),
              Set(server.workoutSessionSets.map(\.id)) == Set(desired.workoutSessionSets.map(\.id)) else {
            throw ActiveWorkoutSyncError.conflict(statusCode: 409)
        }
        guard try store.loadByID(session.id)?.session == session,
              var local = session.exercises.first(where: { $0.id == desired.id }) else {
            throw CancellationError()
        }
        // Reps, skips and a finish may already be saved locally. Merge only the
        // plan and lock versions. A second choice in flight still needs its own PATCH.
        local.lockVersion = server.lockVersion
        var swaps = pendingSwapIDs
        let stillSelected = local.selectedExerciseID == server.selectedExerciseID &&
            local.selectedExercise.loadType == server.selectedExercise.loadType
        if stillSelected {
            swaps.remove(local.id)
            local.workoutTemplateExerciseOptionID = optionID
            local.plannedWorkingLoadValue = server.plannedWorkingLoadValue
            local.progressionIncrement = server.progressionIncrement
        }
        var updates = pendingSetUpdates
        for index in local.workoutSessionSets.indices {
            let id = local.workoutSessionSets[index].id
            guard let remote = server.workoutSessionSets.first(where: { $0.id == id }) else {
                throw ActiveWorkoutSyncError.setMissingFromServer
            }
            local.workoutSessionSets[index].lockVersion = remote.lockVersion
            if stillSelected { local.workoutSessionSets[index].plannedLoadValue = remote.plannedLoadValue }
            if let queued = updates.firstIndex(where: { $0.setID == id }) {
                if updates[queued].payload.completionState == .pending {
                    updates.remove(at: queued)
                } else {
                    updates[queued].payload.lockVersion = remote.lockVersion
                    updates[queued].clearBeforeSwap = nil
                    updates[queued].supersededPayload = nil
                }
            }
        }
        let merged = session.merging(local)
        try store.save(ActiveWorkoutState(
            session: merged, workoutTemplate: workoutTemplate, pendingSwapIDs: swaps,
            pendingSetUpdates: updates, pendingSessionUpdate: pendingSessionUpdate, syncIssues: syncIssues
        ))
        session = merged
        pendingSwapIDs = swaps
        pendingSetUpdates = updates
        errorMessage = nil
    }

    func retryPendingSetUpdates() async {
        guard !pendingSetUpdates.isEmpty else {
            return
        }

        var attempted = Set<UUID>()
        var hadTransientFailure = false

        // A set or a finish can be saved while an earlier request is in flight.
        while pendingSwapIDs.isEmpty, let pendingUpdate = pendingSetUpdates.first(where: { !attempted.contains($0.setID) }) {
            attempted.insert(pendingUpdate.setID)
            uploadingSet = pendingUpdate
            defer { uploadingSet = nil }
            do {
                let syncedSet = try await syncPendingSetUpdate(pendingUpdate)
                guard try store.loadByID(session.id)?.session == session else { return }
                guard syncedSet.id == pendingUpdate.setID else {
                    throw ActiveWorkoutSyncError.setMissingFromServer
                }
                guard var latest = pendingSetUpdates.first(where: { $0.setID == syncedSet.id }) else { return }
                var nextRemainingUpdates = pendingSetUpdates.removing(setID: syncedSet.id)
                let nextSyncIssues = syncIssues.removing(setID: syncedSet.id)
                var result = syncedSet
                if latest.payload != pendingUpdate.payload || latest.clearBeforeSwap == true {
                    // Keep the correction visible and durable. Only advance its server version.
                    guard var local = session.set(id: syncedSet.id) else { return }
                    local.lockVersion = syncedSet.lockVersion
                    local.updatedAt = syncedSet.updatedAt
                    result = local
                    latest.payload.lockVersion = syncedSet.lockVersion
                    latest.supersededPayload = nil
                    nextRemainingUpdates.append(latest)
                    attempted.remove(syncedSet.id)
                }
                let updatedSession = session.merging(result)

                try store.save(
                    ActiveWorkoutState(
                        session: updatedSession,
                        workoutTemplate: workoutTemplate,
                        pendingSessionCreation: pendingSessionCreation,
                        pendingSwapIDs: pendingSwapIDs,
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
                    // A rejected request must not consume a correction made during the upload.
                    guard pendingSetUpdates.contains(pendingUpdate) else {
                        attempted.remove(pendingUpdate.setID)
                        continue
                    }
                    let nextRemainingUpdates = pendingSetUpdates.removing(setID: pendingUpdate.setID)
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
                                pendingSwapIDs: pendingSwapIDs,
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
            errorMessage = connectionFailed ? nil : "Set saved locally. Sync pending."
        } else {
            errorMessage = nil
        }
    }

    func retryPendingSessionUpdate() async {
        guard let pendingSessionUpdate, pendingSessionCreation == nil, pendingSwapIDs.isEmpty,
              pendingSetUpdates.isEmpty, syncIssues.isEmpty else {
            return
        }

        do {
            let syncedSession = try await syncPendingSessionUpdate(pendingSessionUpdate)
            guard syncedSession.id == session.id, syncedSession.matches(pendingSessionUpdate.payload) else {
                throw ActiveWorkoutStatusSyncError.needsAttention
            }
            if syncedSession.status == .completed {
                try? store.rememberCompleted([syncedSession])
            }
            try store.remove(session.id)
            session = syncedSession
            self.pendingSessionUpdate = nil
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

    private func completionState(actualReps: Int, targetRepMin: Int) -> WorkoutSessionSetCompletionState {
        actualReps >= targetRepMin ? .completed : .attemptedButTargetNotMet
    }

    private func refreshPendingSyncCount() {
        pendingSyncCount = pendingSetUpdates.count + pendingSwapIDs.count +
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

            // Recover a lost acknowledgement only for our exact preceding write.
            let acknowledgedEarlierEdit = pendingUpdate.supersededPayload.map {
                refreshedSet.lockVersion == $0.lockVersion + 1 && refreshedSet.matches($0)
            } ?? false
            guard refreshedSet.canAcceptPendingSync || acknowledgedEarlierEdit else {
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

        if let error = self as? WorkoutTemplateAPIError, case let .rejected(statusCode) = error {
            return statusCode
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

private extension ActiveWorkoutState {
    mutating func queueReplacement(_ exercise: WorkoutSessionExercise) {
        session = session.merging(exercise)
        pendingSwapIDs.insert(exercise.id)
        let ids = Set(exercise.workoutSessionSets.map(\.id))
        for i in pendingSetUpdates.indices where ids.contains(pendingSetUpdates[i].setID) {
            pendingSetUpdates[i].clearBeforeSwap = true
        }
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
