import Foundation

@MainActor
final class WorkoutTemplatesViewModel: ObservableObject {
    enum LibraryStatus { case loading, ready, offline }

    @Published private(set) var templates: [WorkoutTemplate] = []
    @Published private(set) var exercises: [Exercise] = []
    @Published private(set) var activeSession: WorkoutSession?
    @Published private(set) var activeWorkoutTemplate: WorkoutTemplate?
    @Published private(set) var libraryStatus = LibraryStatus.loading
    @Published private(set) var startingTemplateID: UUID?
    @Published var errorMessage: String?

    private var refreshID: UUID?
    private var isSavingOrder = false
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
        self.sync = configurationStore.map { LibrarySync(store: $0) } ?? .shared
        self.now = now
        self.makeID = makeID
    }

    func load() async {
        guard !isSavingOrder else { return }
        let id = UUID()
        refreshID = id
        libraryStatus = .loading
        errorMessage = nil
        refreshActiveSession()

        do {
            if let cachedConfiguration = try configurationStore.load() {
                templates = cachedConfiguration.templates
                exercises = cachedConfiguration.exercises
            }
        } catch {
            errorMessage = "Could not load saved workout templates."
        }

        do {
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
                self.templates = current.templates
                self.exercises = current.exercises
                libraryStatus = .ready
                return
            }
            var configuration = try sync.snapshot()
            configuration.templates = templates
            configuration.refreshExercises(exercises)
            self.templates = configuration.templates
            self.exercises = configuration.exercises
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

    func saveOrder(_ order: [WorkoutTemplate]) async throws {
        isSavingOrder = true
        defer { isSavingOrder = false }
        templates = try await templateAPIClient.reorder(order)
        refreshID = nil
        libraryStatus = .ready
        errorMessage = nil
        do {
            try cacheTemplates()
        } catch {
            errorMessage = "Order saved. Refresh Workouts to save it for offline use."
        }
    }

    func startWorkout(template: WorkoutTemplate) async -> WorkoutSession? {
        errorMessage = nil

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

    // A different tab or the web editor may have changed the library since Home loaded.
    private func cacheTemplates() throws {
        var state = try sync.snapshot()
        state.templates = templates
        try sync.commit(state)
    }

    func refreshExercises() async -> LibraryStatus {
        if exercises.isEmpty, let state = try? configurationStore.load() { exercises = state.exercises }
        do {
            let revision = sync.revision
            let remote = try await exerciseAPIClient.listExercises()
            var state = try sync.snapshot()
            if revision == sync.revision {
                state.refreshExercises(remote)
                try configurationStore.save(state)
            }
            exercises = state.exercises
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
            await sync.retry()
            let payload = form.payload(lockVersion: template?.lockVersion)
            let savedTemplate = try await saveTemplate(payload, existingTemplate: template)
            upsert(savedTemplate)
            do {
                try cacheTemplates()
            } catch {
                // Rails has saved the workout. Submitting the form again would duplicate it.
                errorMessage = "Workout saved. Refresh Workouts to download it for offline use."
            }
            return true
        } catch {
            errorMessage = "Could not save workout template."
            return false
        }
    }

    private func saveTemplate(
        _ payload: WorkoutTemplatePayload,
        existingTemplate: WorkoutTemplate?
    ) async throws -> WorkoutTemplate {
        if let existingTemplate {
            return try await templateAPIClient.updateWorkoutTemplate(id: existingTemplate.id, payload: payload)
        }

        return try await templateAPIClient.createWorkoutTemplate(payload)
    }

    private func upsert(_ template: WorkoutTemplate) {
        if let index = templates.firstIndex(where: { $0.id == template.id }) {
            templates[index] = template
        } else {
            templates.append(template)
        }
    }
}

extension WorkoutTemplate {
    var canStart: Bool {
        !slots.isEmpty && slots.allSatisfy { slot in
            !slot.setPrescriptions.isEmpty && slot.exerciseOptions.contains {
                $0.isDefault || $0.exerciseID == slot.defaultExerciseID
            }
        }
    }
}
