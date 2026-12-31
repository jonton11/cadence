import Foundation

@MainActor
final class ExercisesViewModel: ObservableObject {
    @Published private(set) var exercises: [Exercise] = []
    @Published private(set) var archived: [Exercise] = []
    @Published private(set) var isLoading = true
    @Published var errorMessage: String?

    private let apiClient: ExerciseAPIClient

    init(apiClient: ExerciseAPIClient = .live) {
        self.apiClient = apiClient
    }

    @Published private(set) var changes: [ExerciseChange] = []

    func reload() {
        guard let state = try? LibrarySync.shared.snapshot() else { return }
        exercises = state.activeExercises
        archived = state.exercises.filter { $0.archivedAt != nil }
        changes = state.exerciseChanges ?? []
    }

    func loadExercises() async {
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        reload()
        let sync = LibrarySync.shared
        await sync.retry()
        let revision = sync.revision
        do {
            let remote = try await apiClient.listExercises()
            guard revision == sync.revision else { return }
            var state = try sync.snapshot()
            state.refreshExercises(remote)
            try sync.store.save(state)
        } catch {
            if exercises.isEmpty && archived.isEmpty { errorMessage = "Could not load exercises." }
        }
        reload()
    }

    func setArchived(_ archived: Bool, exercise: Exercise) {
        do {
            try LibrarySync.shared.setArchived(archived, exercise: exercise)
            errorMessage = nil
            reload()
            Task { await LibrarySync.shared.retry() }
        } catch { errorMessage = "Couldn’t update this exercise. Review pending changes and try again." }
    }

    func retryArchive(_ change: ExerciseChange) {
        do {
            try LibrarySync.shared.retryArchive(change)
            Task { await LibrarySync.shared.retry() }
        } catch { errorMessage = "Couldn’t update the archive. Refresh and try again." }
    }

    func save(form: ExerciseFormState, exercise: Exercise?, resolving conflict: Exercise? = nil) async -> Bool {
        do {
            _ = try LibrarySync.shared.save(form, editing: exercise, resolving: conflict)
            errorMessage = nil
            reload()
            Task { await LibrarySync.shared.retry() }
            return true
        } catch {
            return false
        }
    }
}
