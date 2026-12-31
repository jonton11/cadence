import Foundation

@MainActor
final class WorkoutTemplatesViewModel: ObservableObject {
    enum LibraryStatus { case loading, ready, offline }

    @Published private(set) var templates: [WorkoutTemplate] = []
    @Published private(set) var archived: [WorkoutTemplate] = []
    @Published private(set) var exercises: [Exercise] = []
    @Published private(set) var activeSession: WorkoutSession?
    @Published private(set) var activeWorkoutTemplate: WorkoutTemplate?
    @Published private(set) var libraryStatus = LibraryStatus.loading
    @Published private(set) var startingTemplateID: UUID?
    @Published var errorMessage: String?

    private var refreshID: UUID?
    @Published private(set) var waitingForSync = false
    @Published private(set) var conflict: PlanChange?
    private let templateAPIClient: WorkoutTemplateAPIClient
    private let exerciseAPIClient: ExerciseAPIClient
    private let activeWorkoutStore: ActiveWorkoutStore
    let sync: LibrarySync
    private var configurationStore: WorkoutConfigurationStore { sync.store }
    private let now: () -> Date
    private let makeID: () -> UUID

    init(
        templateAPIClient: WorkoutTemplateAPIClient = .live,
        exerciseAPIClient: ExerciseAPIClient = .live,
        activeWorkoutStore: ActiveWorkoutStore = .live,
        configurationStore: WorkoutConfigurationStore? = nil,
        now: @escaping () -> Date = Date.init,
        makeID: @escaping () -> UUID = UUID.init
    ) {
        self.templateAPIClient = templateAPIClient
        self.exerciseAPIClient = exerciseAPIClient
        self.activeWorkoutStore = activeWorkoutStore
        self.sync = configurationStore.map { store in
            LibrarySync(store: store, uploadPlan: { try await templateAPIClient.uploadPlan($0) },
                        upload: { try await exerciseAPIClient.upload($0) })
        } ?? .shared
        self.now = now
        self.makeID = makeID
        reloadLibrary()
    }

    func load() async {
        let id = UUID()
        refreshID = id
        libraryStatus = .loading
        errorMessage = nil
        refreshActiveSession()

        do {
            if try configurationStore.load() != nil { reloadLibrary() }
        } catch {
            errorMessage = "Could not load saved workout templates."
        }

        do {
            await sync.retry()
            reloadLibrary()
            try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: activeWorkoutStore)
        } catch {
            errorMessage = "Could not load workouts awaiting sync."
        }

        do {
            let revision = sync.revision
            async let fetchedTemplates = templateAPIClient.listWorkoutTemplates()
            async let fetchedExercises = exerciseAPIClient.listExercises()
            let (templates, exercises) = try await (fetchedTemplates, fetchedExercises)
            guard refreshID == id else { return }
            guard revision == sync.revision else {
                let current = try sync.snapshot()
                display(current)
                libraryStatus = .ready
                return
            }
            var configuration = try sync.snapshot()
            if configuration.planChanges?.isEmpty != false { configuration.templates = templates }
            configuration.refreshExercises(exercises)
            display(configuration)
            libraryStatus = .ready
            do {
                try configurationStore.save(configuration)
            } catch {
                errorMessage = "Could not save workout templates for offline use."
            }
        } catch {
            guard refreshID == id else { return }
            libraryStatus = .offline
        }
    }

    func reloadLibrary() {
        guard let state = try? configurationStore.load() else { return }
        if libraryStatus == .loading { libraryStatus = .offline }
        display(state)
    }

    private func display(_ state: WorkoutConfigurationSnapshot) {
        templates = state.activeTemplates
        archived = state.templates.filter { $0.archivedAt != nil }
        exercises = state.activeExercises
        waitingForSync = state.planChanges?.isEmpty == false
        conflict = state.planChanges?.first { $0.id == state.planConflict }
    }

    // Discard only the explicitly reviewed plan (or order). Keep workouts,
    // their in-flight snapshots, and other pending library edits intact.
    func useMac(_ change: PlanChange) async {
        do {
            let revision = sync.revision
            let remote = try await templateAPIClient.listWorkoutTemplates()
            var state = try sync.snapshot()
            guard revision == sync.revision, state.planConflict == change.id else { return }
            switch change.action {
            case .archive(let row, _):
                guard let mac = remote.first(where: { $0.id == row.id }),
                      let i = state.templates.firstIndex(where: { $0.id == row.id }) else { return }
                state.planChanges?.removeFirst()
                for index in (state.planChanges ?? []).indices {
                    state.planChanges?[index].advance(after: mac, includingSlots: false)
                }
                if state.planChanges?.contains(where: { $0.edits(row.id) || $0.changesArchive(row.id) }) != true {
                    state.templates[i] = mac
                }
            case .order:
                state.planChanges?.removeAll { if case .order = $0.action { return true }; return false }
                let saved = state.templates
                state.templates = remote.map { server in
                    if state.hasPlanEdit(server.id) || state.planChanges?.contains(where: { $0.changesArchive(server.id) }) == true,
                       let local = saved.first(where: { $0.id == server.id }) {
                        return local
                    }
                    return server
                } + saved.filter { row in state.hasPlanEdit(row.id) && !remote.contains { $0.id == row.id } }
            case .save(let edit):
                guard let mac = remote.first(where: { $0.id == edit.client_id }),
                      let i = state.templates.firstIndex(where: { $0.id == mac.id }) else {
                    errorMessage = "Restore the workout on the Mac, then try again."
                    return
                }
                if state.planChanges?.contains(where: { $0.changesArchive(mac.id) }) == true {
                    let localDate = state.templates[i].archivedAt
                    state.templates[i] = mac
                    state.templates[i].archivedAt = localDate
                } else { state.templates[i] = mac }
                state.planChanges?.removeAll { $0.edits(mac.id) }
                for index in (state.planChanges ?? []).indices {
                    state.planChanges?[index].advance(after: mac, includingSlots: true)
                }
            }
            state.planConflict = nil
            state.reapplyExercises()
            try saveLibrary(state)
        } catch { errorMessage = "Couldn’t load the Mac version. Your edits are still on this iPhone." }
    }

    private func saveLibrary(_ state: WorkoutConfigurationSnapshot) throws {
        try sync.commit(state)
        refreshID = nil
        libraryStatus = .ready
        errorMessage = nil
        reloadLibrary()
        Task { await sync.retry(); reloadLibrary() }
    }

    func setArchived(_ archived: Bool, template: WorkoutTemplate) {
        do {
            var state = try sync.snapshot()
            guard state.setArchived(archived, templateID: template.id, now: now()) else { return }
            try saveLibrary(state)
        } catch { errorMessage = "Couldn’t update the workout on this iPhone." }
    }

    func saveOrder(_ order: [WorkoutTemplate]) async throws {
        var state = try sync.snapshot()
        let ids = order.map(\.id)
        guard !ids.isEmpty, Set(ids).count == ids.count,
              Set(ids) == Set(state.activeTemplates.map(\.id)) else { throw WorkoutTemplateAPIError.requestFailed }
        let rows = Dictionary(uniqueKeysWithValues: state.activeTemplates.map { ($0.id, $0) })
        let ordered = ids.compactMap { rows[$0] }
        state.templates = ordered + state.templates.filter { $0.archivedAt != nil }
        state.queue(.init(action: .order(ordered.map { .init(id: $0.id, lock_version: $0.lockVersion) })))
        try saveLibrary(state)
    }

    func startWorkout(template: WorkoutTemplate) async -> WorkoutSession? {
        errorMessage = nil
        // Today or Repeat can still hold a plan from before an in-workout edit.
        let template = (try? configurationStore.load()?.templates.first { $0.id == template.id }) ?? template

        do {
            if let activeWorkoutState = try activeWorkoutStore.loadActive() {
                activeSession = activeWorkoutState.session
                activeWorkoutTemplate = activeWorkoutState.workoutTemplate
                errorMessage = "Finish or cancel the active workout before starting another."
                return nil
            }
        } catch {
            errorMessage = "Could not load active workout."
            return nil
        }

        guard template.archivedAt == nil else {
            errorMessage = "Restore this workout before starting it."
            return nil
        }
        guard template.canStart else {
            errorMessage = "Add an exercise with at least one set before starting this workout."
            return nil
        }

        startingTemplateID = template.id
        defer {
            startingTemplateID = nil
        }

        do {
            let draft = try WorkoutSessionDraft(template: template, startedAt: now(), makeID: makeID)
            try activeWorkoutStore.save(
                ActiveWorkoutState(
                    session: draft.session,
                    workoutTemplate: template,
                    pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload)
                )
            )
            activeSession = draft.session
            activeWorkoutTemplate = template
            return draft.session
        } catch {
            errorMessage = "Could not start workout."
            return nil
        }
    }

    func refreshActiveSession() {
        do {
            let state = try activeWorkoutStore.loadActive()
            activeSession = state?.session
            activeWorkoutTemplate = state?.workoutTemplate
        } catch {
            errorMessage = "Could not load active workout."
        }
    }

    func refreshExercises() async -> LibraryStatus {
        if exercises.isEmpty, let state = try? configurationStore.load() { exercises = state.activeExercises }
        do {
            let revision = sync.revision
            let remote = try await exerciseAPIClient.listExercises()
            var state = try sync.snapshot()
            if revision == sync.revision {
                state.refreshExercises(remote)
                try configurationStore.save(state)
            }
            exercises = state.activeExercises
            return .ready
        } catch {
            return .offline
        }
    }

    func createExercise(_ form: ExerciseFormState) async throws -> Exercise {
        let exercise = try sync.save(form)
        Task { await sync.retry() }
        exercises.append(exercise)
        exercises.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return exercise
    }

    func save(form: WorkoutTemplateFormState, template: WorkoutTemplate?) async -> Bool {
        errorMessage = nil

        if let message = form.validationMessage {
            errorMessage = message
            return false
        }
        do {
            var state = try sync.snapshot()
            let plan = try WorkoutTemplate.local(form, original: template, exercises: state.exercises)
            if let template {
                guard let i = state.templates.firstIndex(where: { $0.id == template.id && $0.archivedAt == nil }) else { return false }
                state.templates[i] = plan
            } else {
                state.templates.append(plan)
            }
            if let first = state.planChanges?.first, first.id == state.planConflict,
               case .save(let edit) = first.action, edit.client_id == plan.id, edit.workout_template.lockVersion == nil {
                state.planChanges?.removeAll { $0.edits(plan.id) }
                state.planChanges?.insert(.init(action: .save(.init(plan: plan, original: nil))), at: 0)
                state.planConflict = nil
            } else {
                state.queue(.init(action: .save(.init(plan: plan, original: template))))
            }
            try saveLibrary(state)
            return true
        } catch {
            errorMessage = "Could not save the workout on this iPhone."
            return false
        }
    }

}

extension WorkoutTemplate {
    var canStart: Bool {
        archivedAt == nil && !slots.isEmpty && slots.allSatisfy { slot in
            !slot.setPrescriptions.isEmpty && slot.exerciseOptions.contains {
                $0.isDefault || $0.exerciseID == slot.defaultExerciseID
            }
        }
    }
}
