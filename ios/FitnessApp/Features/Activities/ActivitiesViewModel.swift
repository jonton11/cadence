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

// Keep every entry durable until Rails acknowledges its client ID.
@MainActor
final class ActivityJournal: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let date: Date
        var notes: String?
        var pending: Bool

        // Missing fields are rest days from the original offline journal.
        var movement: ActivityKind?
        var endedAt: Date?
        var focusTags: [String]?
        var kind: ActivityKind { movement ?? .restDay }
        var oura: OuraWorkout?
        var manualActivityID: UUID?
        var title: String { oura?.workoutType ?? kind.title }

        // Mirror Activities::Create for offline imports and late manual logs.
        func overlaps(_ start: Date, _ end: Date?, duplicate: Bool = false) -> Bool {
            guard let endedAt, let end, endedAt > date, end > start else {
                return !duplicate && abs(start.timeIntervalSince(date)) <= 300
            }
            let overlap = min(end, endedAt).timeIntervalSince(max(start, date))
            let a = endedAt.timeIntervalSince(date), b = end.timeIntervalSince(start)
            return duplicate ? overlap >= 0.8 * max(a, b) : overlap >= 0.5 * min(a, b)
        }

        func duplicates(_ other: Entry) -> Bool {
            oura != nil && oura?.workoutType == other.oura?.workoutType &&
                overlaps(other.date, other.endedAt, duplicate: true)
        }

        func matches(_ activity: Activity) -> Bool {
            guard activity.source == .manual, let recorded = activity.startedAt.workoutHistoryDate else { return false }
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
                                  endedAt: endedAt?.apiTimestamp, notes: notes, focusTags: focusTags ?? [], oura: oura)
        }
    }

    @Published private var rows: [Entry] = []

    // Project linked rows only for display. Both originals stay in the outbox.
    var entries: [Entry] {
        let imports = rows.filter { $0.oura != nil }
        guard !imports.isEmpty else { return rows }
        var linked = Set(imports.compactMap(\.manualActivityID))
        let manual = rows.filter { $0.oura == nil && ($0.kind == .basketball || $0.kind == .other) }
        var result = imports.map { entry in
            var combined = entry
            let match: Entry?
            if let id = entry.manualActivityID {
                match = manual.first { $0.id == id }
            } else {
                match = manual.filter {
                    !linked.contains($0.id) && $0.kind == entry.kind && entry.overlaps($0.date, $0.endedAt)
                }.min { abs($0.date.timeIntervalSince(entry.date)) < abs($1.date.timeIntervalSince(entry.date)) }
            }
            if let match {
                linked.insert(match.id)
                combined.notes = match.notes
                combined.focusTags = match.focusTags
                combined.pending = entry.pending || match.pending
            }
            return combined
        }
        result += rows.filter { $0.oura == nil && !linked.contains($0.id) }
        return result.sorted { $0.date > $1.date }
    }

    // Use one Oura session per completed lift, choosing the closest start.
    // A second activity stays visible if the best match already has a reading.
    private func strengthMatches(_ sessions: [WorkoutSession]) -> [UUID: Entry] {
        var available = entries.filter { $0.oura?.workoutType == "Strength training" }
        var matches: [UUID: Entry] = [:]
        for session in sessions where session.status == .completed {
            guard !available.isEmpty else { break }
            guard let start = session.startedAt.workoutHistoryDate,
                  let end = session.completedAt?.workoutHistoryDate, end > start else { continue }
            let candidates = available.indices.filter { available[$0].overlaps(start, end) }
            if let index = candidates.min(by: {
                abs(available[$0].date.timeIntervalSince(start)) < abs(available[$1].date.timeIntervalSince(start))
            }) {
                matches[session.id] = available.remove(at: index)
            }
        }
        return matches
    }

    func movements(excluding sessions: [WorkoutSession]) -> [Entry] {
        let matched = Set(strengthMatches(sessions).values.map(\.id))
        return entries.filter { !matched.contains($0.id) }
    }

    func strengthContext(for session: WorkoutSession, in sessions: [WorkoutSession] = []) -> Entry? {
        strengthMatches(sessions.isEmpty ? [session] : sessions)[session.id]
    }

    func importWorkouts(_ workouts: [OuraWorkout]) throws {
        guard !readFailed else { throw CocoaError(.fileReadCorruptFile) }
        var updated = rows
        for workout in workouts {
            guard let start = workout.startedAt.workoutHistoryDate,
                  let end = workout.endedAt.workoutHistoryDate, end > start else { continue }
            let entry = Entry(id: workout.id, date: start, notes: nil, pending: true, movement: workout.kind,
                              endedAt: end, oura: workout)
            if !updated.contains(where: { $0.id == entry.id || $0.duplicates(entry) }) {
                updated.append(entry)
            }
        }
        if updated != rows { try commit(updated) }
    }

    @Published private(set) var readFailed = false
    @Published private(set) var needsAttention = false
    var hasPending: Bool { rows.contains(where: \.pending) }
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
        var updated = rows
        for activity in activities {
            guard let date = activity.startedAt.workoutHistoryDate else { continue }
            if activity.source == .oura {
                guard let workout = activity.oura, workout.id == activity.id else { continue }
                let imported = Entry(id: activity.id, date: date, notes: activity.notes, pending: false,
                                     movement: activity.kind, endedAt: activity.endedAt?.workoutHistoryDate,
                                     focusTags: activity.focusTags, oura: workout, manualActivityID: activity.manualActivityID)
                // A conflicting UUID must never acknowledge an unrelated pending row.
                if let local = updated.first(where: { $0.id == imported.id }), !local.duplicates(imported) { continue }
                updated.removeAll { $0.duplicates(imported) }
                updated.append(imported)
            } else if let index = updated.firstIndex(where: { $0.id == activity.id }) {
                guard updated[index].pending, updated[index].matches(activity) else { continue }
                updated[index].pending = false
            } else {
                updated.append(Entry(id: activity.id, date: date, notes: activity.notes, pending: false,
                                     movement: activity.kind, endedAt: activity.endedAt?.workoutHistoryDate,
                                     focusTags: activity.focusTags))
            }
        }
        if updated != rows { try commit(updated) }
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
                rows = try JSONDecoder().decode([Entry].self, from: data)
            }
        } catch {
            readFailed = true
        }
    }

    func entry(on date: Date, calendar: Calendar = .current) -> Entry? {
        rows.first { $0.kind == .restDay && calendar.isDate($0.date, inSameDayAs: date) }
    }

    func record(_ draft: ActivityDraft) -> String? {
        guard !readFailed else { return "Couldn’t open your saved entries." }
        guard !rows.contains(where: { $0.id == draft.id }) else { return "Already saved." }
        if draft.kind == .restDay, entry(on: draft.startedAt) != nil {
            return "A rest day is already logged for this date."
        }
        let day = Entry(id: draft.id, date: draft.startedAt, notes: draft.notes.trimmedOrNil, pending: true,
                        movement: draft.kind, endedAt: draft.endedAt, focusTags: draft.focusTags.uniqueCommaSeparatedValues)
        do {
            try commit(rows + [day])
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
        rows = sorted
    }

    func sync() async {
        guard !syncing, !readFailed else { return }
        syncing = true
        defer { syncing = false }
        needsAttention = false
        for day in rows where day.pending {
            guard !Task.isCancelled else { return }
            do {
                let saved = try await create(day.payload)
                guard !Task.isCancelled else { return }
                if let workout = day.oura {
                    guard saved.source == .oura, let imported = saved.oura, imported.id == saved.id,
                          workout.workoutType == imported.workoutType,
                          let start = saved.startedAt.workoutHistoryDate,
                          day.overlaps(start, saved.endedAt?.workoutHistoryDate, duplicate: true) else {
                        needsAttention = true
                        continue
                    }
                    try merge([saved])
                    continue
                }
                guard day.matches(saved),
                      let index = rows.firstIndex(where: { $0.id == day.id }) else {
                    needsAttention = true
                    continue
                }
                // Include any days logged while this request was in flight.
                var updated = rows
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
