import Foundation

struct WorkoutHistoryEntry: Equatable, Identifiable {
    enum SyncState: Equatable {
        case pending
        case needsAttention
    }

    var session: WorkoutSession
    var syncState: SyncState?

    var id: UUID {
        session.id
    }
}

@MainActor
final class WorkoutHistoryViewModel: ObservableObject {
    @Published private(set) var entries: [WorkoutHistoryEntry] = []
    @Published private(set) var cancellationSyncState: WorkoutHistoryEntry.SyncState?
    @Published private(set) var isLoading = false
    @Published private(set) var isOffline = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    @Published var errorMessage: String?

    private let activeWorkoutStore: ActiveWorkoutStore
    private let retryFinishedWorkouts: (ActiveWorkoutStore) async throws -> Void
    private let listWorkoutSessions: (Int) async throws -> WorkoutSessionPage
    private var serverSessions: [WorkoutSession] = []
    private var nextOffset = 0

    init(
        activeWorkoutStore: ActiveWorkoutStore = .live,
        retryFinishedWorkouts: @escaping (ActiveWorkoutStore) async throws -> Void = { store in
            try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store)
        },
        listWorkoutSessions: @escaping (Int) async throws -> WorkoutSessionPage = { offset in
            try await WorkoutSessionAPIClient.live.listWorkoutSessions(offset: offset)
        }
    ) {
        self.activeWorkoutStore = activeWorkoutStore
        self.retryFinishedWorkouts = retryFinishedWorkouts
        self.listWorkoutSessions = listWorkoutSessions
    }

    func load() async {
        guard !isLoading else {
            return
        }

        isLoading = true
        defer {
            isLoading = false
        }

        var storeErrorMessage: String?
        do {
            entries = try mergedEntries()
            try await retryFinishedWorkouts(activeWorkoutStore)
        } catch {
            storeErrorMessage = "Could not load workouts awaiting sync."
        }

        do {
            let page = try await listWorkoutSessions(0)
            try? activeWorkoutStore.rememberCompleted(page.sessions)
            serverSessions = page.sessions
            applyPagination(page)
            isOffline = false
            errorMessage = storeErrorMessage
        } catch let error as URLError where error.code != .cancelled {
            isOffline = true
            canLoadMore = false
            errorMessage = storeErrorMessage
            do {
                appendServerSessions(try activeWorkoutStore.cachedSessions())
            } catch {
                errorMessage = storeErrorMessage ?? "Could not read saved history."
            }
        } catch {
            guard !Task.isCancelled else { return }
            isOffline = false
            errorMessage = storeErrorMessage ?? "Could not refresh workout history."
        }
        refreshEntries()
    }

    func loadMore() async {
        guard canLoadMore, !isLoading, !isLoadingMore else {
            return
        }

        isLoadingMore = true
        defer {
            isLoadingMore = false
        }

        let page: WorkoutSessionPage
        do {
            page = try await listWorkoutSessions(nextOffset)
        } catch {
            errorMessage = "Could not load more workout history."
            return
        }

        appendServerSessions(page.sessions)
        applyPagination(page)

        errorMessage = nil
        refreshEntries()
    }

    private func refreshEntries() {
        do {
            entries = try mergedEntries()
        } catch {
            entries = serverSessions.map { WorkoutHistoryEntry(session: $0, syncState: nil) }
            errorMessage = "Could not load workouts awaiting sync."
        }
    }

    private func mergedEntries() throws -> [WorkoutHistoryEntry] {
        let pending = try activeWorkoutStore.pendingWorkouts()
        let cancellations = pending.filter { $0.session.status == .canceled }
        cancellationSyncState = cancellations.isEmpty ? nil :
            (cancellations.contains(where: \.needsAttention) ? .needsAttention : .pending)
        let localEntries = pending.compactMap { state -> WorkoutHistoryEntry? in
            guard state.session.status == .completed else { return nil }
            return WorkoutHistoryEntry(session: state.session, syncState: state.needsAttention ? .needsAttention : .pending)
        }
        let localIDs = Set(localEntries.map(\.id))
        let remoteEntries = serverSessions.compactMap { session -> WorkoutHistoryEntry? in
            guard !localIDs.contains(session.id) else { return nil }
            return WorkoutHistoryEntry(session: session, syncState: nil)
        }
        return (localEntries + remoteEntries).sorted { $0.session.startedAt > $1.session.startedAt }
    }

    private func appendServerSessions(_ sessions: [WorkoutSession]) {
        let existingIDs = Set(serverSessions.map(\.id))
        serverSessions.append(contentsOf: sessions.filter { !existingIDs.contains($0.id) })
    }

    private func applyPagination(_ page: WorkoutSessionPage) {
        nextOffset = page.nextOffset
        canLoadMore = page.hasNextPage
    }
}
