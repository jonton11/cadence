import Foundation

struct ActivityDraft: Equatable {
    var id: UUID
    var kind: ActivityKind
    var startedAt: Date
    var endedAt: Date?
    var notes: String
    var focusTags: String

    init(
        id: UUID = UUID(),
        kind: ActivityKind,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        notes: String = "",
        focusTags: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.notes = notes
        self.focusTags = focusTags
    }
}

@MainActor
final class ActivitiesViewModel: ObservableObject {
    @Published private(set) var activities: [Activity] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var isSaving = false
    @Published private(set) var canLoadMore = false
    @Published var errorMessage: String?

    private let listActivities: (Int) async throws -> ActivityPage
    private let createActivity: (ActivityCreatePayload) async throws -> Activity
    private var nextOffset = 0

    init(apiClient: ActivityAPIClient = .live) {
        listActivities = { offset in
            try await apiClient.listActivities(offset: offset)
        }
        createActivity = { payload in
            try await apiClient.createActivity(payload: payload)
        }
    }

    init(
        listActivities: @escaping (Int) async throws -> ActivityPage,
        createActivity: @escaping (ActivityCreatePayload) async throws -> Activity
    ) {
        self.listActivities = listActivities
        self.createActivity = createActivity
    }

    func load() async {
        guard !isLoading else {
            return
        }

        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
        }

        do {
            let page = try await listActivities(0)
            replaceFirstPage(with: page)
        } catch {
            errorMessage = "Could not load activity history."
        }
    }

    func loadMore() async {
        guard canLoadMore, !isLoadingMore else {
            return
        }

        isLoadingMore = true
        errorMessage = nil
        defer {
            isLoadingMore = false
        }

        do {
            let page = try await listActivities(nextOffset)
            let existingIDs = Set(activities.map(\.id))
            activities.append(contentsOf: page.activities.filter { !existingIDs.contains($0.id) })
            nextOffset = page.nextOffset
            canLoadMore = page.hasNextPage
        } catch {
            errorMessage = "Could not load more activity history."
        }
    }

    func log(draft: ActivityDraft) async -> Bool {
        guard !isSaving else {
            return false
        }

        isSaving = true
        errorMessage = nil
        defer {
            isSaving = false
        }

        let payload = ActivityCreatePayload(
            id: draft.id,
            kind: draft.kind,
            startedAt: draft.startedAt.apiTimestamp,
            endedAt: draft.endedAt?.apiTimestamp,
            notes: draft.notes.trimmedOrNil,
            focusTags: draft.focusTags.uniqueCommaSeparatedValues
        )

        do {
            _ = try await createActivity(payload)
        } catch {
            errorMessage = "Could not log activity."
            return false
        }

        do {
            let page = try await listActivities(0)
            replaceFirstPage(with: page)
        } catch {
            nextOffset = 0
            canLoadMore = false
            errorMessage = "Activity logged, but history could not be refreshed."
        }

        return true
    }

    private func replaceFirstPage(with page: ActivityPage) {
        activities = page.activities
        nextOffset = page.nextOffset
        canLoadMore = page.hasNextPage
    }
}

private extension String {
    var trimmedOrNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var uniqueCommaSeparatedValues: [String] {
        var seen: Set<String> = []

        return split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

// Keep every manual entry durable until Rails acknowledges its client ID.
@MainActor
final class ActivityJournal: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let date: Date
        let notes: String?
        var pending: Bool

        // Missing fields are rest days from the original offline journal.
        var movement: ActivityKind?
        var endedAt: Date?
        var focusTags: [String]?
        var kind: ActivityKind { movement ?? .restDay }

        func matches(_ activity: Activity) -> Bool {
            guard let recorded = activity.startedAt.workoutHistoryDate else { return false }
            if kind != .restDay {
                guard activity.focusTags == (focusTags ?? []) else { return false }
                if let endedAt {
                    guard let end = activity.endedAt?.workoutHistoryDate, abs(end.timeIntervalSince(endedAt)) < 1 else { return false }
                } else if activity.endedAt != nil { return false }
            }
            return id == activity.id && activity.kind == kind &&
                abs(recorded.timeIntervalSince(date)) < 1 && notes == activity.notes
        }

        var payload: ActivityCreatePayload {
            ActivityCreatePayload(id: id, kind: kind, startedAt: date.apiTimestamp,
                                  endedAt: endedAt?.apiTimestamp, notes: notes, focusTags: focusTags ?? [])
        }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var readFailed = false
    @Published private(set) var needsAttention = false
    var hasPending: Bool { entries.contains(where: \.pending) }
    private let database: FitnessLocalDatabase
    private let key: String
    private let create: (ActivityCreatePayload) async throws -> Activity
    private var syncing = false
    private var refreshing = false

    // Merge by client UUID. The server's first page never replaces the offline queue.
    func refreshRecent() async {
        guard !readFailed, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        guard let page = try? await ActivityAPIClient.live.listActivities(),
              !Task.isCancelled else { return }
        try? merge(page.activities)
    }

    func merge(_ activities: [Activity]) throws {
        guard !readFailed else { return }
        var updated = entries
        for activity in activities {
            guard let date = activity.startedAt.workoutHistoryDate else { continue }
            if let index = updated.firstIndex(where: { $0.id == activity.id }) {
                guard updated[index].pending, updated[index].matches(activity) else { continue }
                updated[index].pending = false
            } else {
                updated.append(Entry(id: activity.id, date: date, notes: activity.notes, pending: false,
                                     movement: activity.kind, endedAt: activity.endedAt?.workoutHistoryDate,
                                     focusTags: activity.focusTags))
            }
        }
        if updated != entries { try commit(updated) }
    }

    static var scope: String {
        let owner = APICredentialsStorage.rememberedUser?.id.uuidString ?? "local"
        let server = APICredentialsStorage.rememberedServer?.absoluteString ?? "local"
        return server + ":" + owner
    }

    convenience init() {
        self.init(database: .shared, scope: Self.scope) { payload in
            try await ActivityAPIClient.live.createActivity(payload: payload)
        }
    }

    init(database: FitnessLocalDatabase, scope: String,
         create: @escaping (ActivityCreatePayload) async throws -> Activity) {
        self.database = database
        self.key = "rest_days:" + scope
        self.create = create
        do {
            if let data = try database.data(forKey: key) {
                entries = try JSONDecoder().decode([Entry].self, from: data)
            }
        } catch {
            readFailed = true
        }
    }

    func entry(on date: Date, calendar: Calendar = .current) -> Entry? {
        entries.first { $0.kind == .restDay && calendar.isDate($0.date, inSameDayAs: date) }
    }

    func record(_ draft: ActivityDraft) -> String? {
        guard !readFailed else { return "Couldn’t open your saved entries." }
        guard !entries.contains(where: { $0.id == draft.id }) else { return "Already saved." }
        if draft.kind == .restDay, entry(on: draft.startedAt) != nil {
            return "A rest day is already logged for this date."
        }
        let day = Entry(id: draft.id, date: draft.startedAt, notes: draft.notes.trimmedOrNil, pending: true,
                        movement: draft.kind, endedAt: draft.endedAt, focusTags: draft.focusTags.uniqueCommaSeparatedValues)
        do {
            try commit(entries + [day])
            return nil
        } catch {
            return "Couldn’t save this entry on your iPhone. Try again."
        }
    }

    private func commit(_ updated: [Entry]) throws {
        let pending = updated.filter(\.pending)
        let recent = updated.filter { !$0.pending }.sorted { $0.date > $1.date }
        let rest = recent.filter { $0.kind == .restDay }.prefix(100)
        let movement = recent.filter { $0.kind != .restDay }.prefix(100)
        let sorted = (pending + rest + movement).sorted { $0.date > $1.date }
        try database.save(JSONEncoder().encode(sorted), forKey: key)
        entries = sorted
    }

    func sync() async {
        guard !syncing, !readFailed else { return }
        syncing = true
        defer { syncing = false }
        needsAttention = false
        for day in entries where day.pending {
            guard !Task.isCancelled else { return }
            do {
                let saved = try await create(day.payload)
                guard !Task.isCancelled else { return }
                guard day.matches(saved),
                      let index = entries.firstIndex(where: { $0.id == day.id }) else {
                    needsAttention = true
                    continue
                }
                // Include any days logged while this request was in flight.
                var updated = entries
                updated[index].pending = false
                try commit(updated)
            } catch is URLError {
                return
            } catch ActivityAPIError.requestFailed(let status) where status == 429 || status >= 500 {
                // A temporarily unavailable server needs a retry, not user intervention.
                return
            } catch {
                if !Task.isCancelled { needsAttention = true }
            }
        }
    }

    func retryWhilePending() async {
        var delay = 30
        while hasPending && !Task.isCancelled {
            await sync()
            guard hasPending else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, 300)
        }
    }
}
