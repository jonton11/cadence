import Foundation

@MainActor
final class HealthSyncViewModel: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var nutritionEnabled: Bool
    @Published private(set) var ouraEnabled: Bool
    @Published private(set) var workoutError: String?
    private let journal: ActivityJournal?
    var syncKinds: [HealthMetricKind] { nutritionEnabled ? HealthMetricKind.allCases : HealthMetricKind.standard }

    @Published private(set) var isSyncing = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var confirmationMessage: String?

    struct Counts {
        var created = 0
        var replayed = 0
        var removed = 0
        var unmatched = 0

        var summary: String {
            var lines = ["\(created.formatted()) new · \(removed.formatted()) removed"]
            if replayed > 0 { lines.append("\(replayed.formatted()) already synced") }
            if unmatched > 0 { lines.append("\(unmatched.formatted()) removal requests skipped (no matching synced sample)") }
            return lines.joined(separator: "\n")
        }
    }

    struct Progress {
        var kind: HealthMetricKind
        var uploading = false
        var counts = Counts()
        var confirmed: Int { counts.created + counts.replayed + counts.removed + counts.unmatched }
        var latestSample: Date?

        var step: Int { (HealthMetricKind.allCases.firstIndex(of: kind) ?? 0) + 1 }
    }

    @Published private(set) var progress: Progress?
    @Published private(set) var waitingForServer = false
    private var manuallyPaused = false
    private var transfer: Task<Void, Never>?
    private let healthKitClient: HealthKitClient
    private let healthSyncStore: HealthSyncStore
    private let ingestMetrics: @Sendable (
        [HealthMetricUpload],
        [UUID], HealthMetricKind, Date?
    ) async throws -> HealthMetricIngestionResult
    private let now: @Sendable () -> Date
    private var syncGeneration = 0

    init(
        healthKitClient: HealthKitClient = .live,
        healthSyncStore: HealthSyncStore = .live,
        journal: ActivityJournal? = nil,
        ingestMetrics: @escaping @Sendable (
            [HealthMetricUpload],
            [UUID], HealthMetricKind, Date?
        ) async throws -> HealthMetricIngestionResult = {
            try await HealthMetricAPIClient.live.ingest($0, deleting: $1, kind: $2, importStart: $3)
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.journal = journal
        ouraEnabled = healthSyncStore.ouraEnabled
        self.healthKitClient = healthKitClient
        self.healthSyncStore = healthSyncStore
        self.ingestMetrics = ingestMetrics
        self.now = now
        isEnabled = healthSyncStore.isEnabled
        nutritionEnabled = healthSyncStore.nutritionEnabled
        lastSyncedAt = healthSyncStore.lastSyncedAt
    }

    var isAvailable: Bool {
        healthKitClient.isAvailable()
    }

    var statusText: String {
        if !isAvailable {
            return "Unavailable"
        }
        if isSyncing {
            return progress == nil ? "Connecting" : "Syncing"
        }
        if waitingForServer { return "Waiting for Mac" }
        return isEnabled ? "Enabled" : "Off"
    }

    func setSyncEnabled(_ shouldEnable: Bool) async {
        if !shouldEnable {
            pause()
            progress = nil
            healthSyncStore.setEnabled(false)
            isEnabled = false
            errorMessage = nil
            confirmationMessage = nil
            return
        }

        await performSync(requestAuthorization: true)
    }

    func setNutritionEnabled(_ enabled: Bool) async {
        guard isEnabled, !isSyncing else { return }
        if !enabled {
            healthSyncStore.nutritionEnabled = false
            nutritionEnabled = false
            progress = nil
            confirmationMessage = nil
            errorMessage = nil
            return
        }
        await performSync(requestAuthorization: false, requestNutrition: true)
    }

    func setOuraEnabled(_ enabled: Bool) async {
        guard isEnabled, !isSyncing else { return }
        workoutError = nil
        if !enabled {
            healthSyncStore.ouraEnabled = false
            ouraEnabled = false
            return
        }
        await performSync(requestAuthorization: false, requestWorkouts: true)
    }

    private func importWorkouts(generation: Int) async throws {
        let start = healthSyncStore.ouraStart(now: now())
        while true {
            let page = try await healthKitClient.workoutChanges(healthSyncStore.ouraAnchor, start)
            try ensureCurrentSync(generation)
            try (journal ?? DailyCheckIn.shared.journal).importWorkouts(page.workouts)
            healthSyncStore.ouraAnchor = page.nextAnchor
            if !page.hasMore { break }
        }
    }

    func syncNow() async {
        await performSync(requestAuthorization: false)
    }

    func syncIfEnabled() async {
        guard isEnabled, !manuallyPaused else {
            return
        }
        await performSync(requestAuthorization: false)
    }

    func retryWhileWaiting(
        wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        var seconds = 30
        while waitingForServer && isEnabled && !manuallyPaused {
            do { try await wait(.seconds(seconds)) } catch { return }
            guard !Task.isCancelled, waitingForServer else { return }
            await syncIfEnabled()
            seconds = min(seconds * 2, 300)
        }
    }

    func pause(manual: Bool = true) {
        if manual {
            manuallyPaused = true
            waitingForServer = false
        }
        syncGeneration += 1
        transfer?.cancel()
        transfer = nil
        isSyncing = false
    }

    func resetForCredentialChange() {
        pause()
        progress = nil
        healthSyncStore.reset()
        ouraEnabled = false
        workoutError = nil
        nutritionEnabled = false
        isEnabled = false
        isSyncing = false
        lastSyncedAt = nil
        errorMessage = nil
        confirmationMessage = nil
    }

    private func performSync(requestAuthorization: Bool, requestNutrition: Bool = false, requestWorkouts: Bool = false) async {
        guard isAvailable, !isSyncing else {
            return
        }

        syncGeneration += 1
        let generation = syncGeneration
        manuallyPaused = false
        isSyncing = true
        progress = nil
        let task = Task {
            await runSync(requestAuthorization: requestAuthorization, requestNutrition: requestNutrition,
                          requestWorkouts: requestWorkouts, generation: generation)
        }
        transfer = task
        await task.value
    }

    private func runSync(requestAuthorization: Bool, requestNutrition: Bool, requestWorkouts: Bool, generation: Int) async {
        guard generation == syncGeneration else { return }
        errorMessage = nil
        confirmationMessage = nil
        defer {
            if generation == syncGeneration {
                transfer = nil
                isSyncing = false
            }
        }

        do {
            if requestAuthorization {
                try await healthKitClient.requestAuthorization()
                try ensureCurrentSync(generation)
                healthSyncStore.setEnabled(true)
                isEnabled = true
            }

            if requestNutrition {
                try await healthKitClient.requestNutrition()
                try ensureCurrentSync(generation)
                healthSyncStore.nutritionEnabled = true
                nutritionEnabled = true
            }
            if requestWorkouts {
                try await healthKitClient.requestWorkouts()
                try ensureCurrentSync(generation)
                healthSyncStore.ouraEnabled = true
                ouraEnabled = true
            }
            if ouraEnabled {
                do {
                    try await importWorkouts(generation: generation)
                    workoutError = nil
                } catch {
                    try ensureCurrentSync(generation)
                    workoutError = "Couldn’t import Oura workouts. Cadence will retry on the next sync."
                }
            }
            try await syncChanges(generation: generation)
            try ensureCurrentSync(generation)
            waitingForServer = false
            let firstRead = lastSyncedAt == nil
            let summary = progress?.counts.summary
            let confirmed = progress?.confirmed ?? 0
            progress = nil
            let syncedAt = now()
            healthSyncStore.saveLastSyncedAt(syncedAt)
            lastSyncedAt = syncedAt
            if firstRead && confirmed == 0 {
                confirmationMessage = "No new samples were available. Check read access in Apple Health if you expected data."
                return
            }
            confirmationMessage = confirmed == 0 ? "Health data is up to date." : summary
        } catch {
            guard generation == syncGeneration else {
                return
            }
            waitingForServer = false
            if let network = error as? URLError, progress?.uploading == true,
               [.timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
                .networkConnectionLost, .dnsLookupFailed].contains(network.code) {
                waitingForServer = true
                progress = nil
                confirmationMessage = "Today reads Apple Health on this iPhone. Uploads retry while Cadence is open."
            } else if case HealthMetricAPIError.requestFailed(statusCode: 401) = error {
                errorMessage = "Check your sign-in to resume Health sync."
            } else if case HealthMetricAPIError.requestFailed(statusCode: 404) = error {
                errorMessage = "Update the Cadence server to resume Health sync."
            } else if error is URLError || error is HealthMetricAPIError {
                errorMessage = "Upload interrupted. Check your server connection and try again."
            } else if progress?.uploading == false {
                errorMessage = "Couldn’t read Apple Health. Unlock your iPhone and try again."
            } else {
                errorMessage = "Health sync failed. Try again."
            }
        }
    }

    private func syncChanges(generation: Int) async throws {

        for kind in syncKinds {
            progress = Progress(kind: kind, counts: progress?.counts ?? Counts())
            let start = healthSyncStore.importStart(for: kind, now: now())
            var anchor = healthSyncStore.anchor(for: kind)
            var hasMore = false

            repeat {
                try ensureCurrentSync(generation)
                progress?.uploading = false
                let batch = try await healthKitClient.changes(kind, anchor, start)
                try ensureCurrentSync(generation)
                if !batch.metrics.isEmpty || !batch.deletedMetricIDs.isEmpty {
                    progress?.uploading = true
                    let result = try await ingestMetrics(batch.metrics, batch.deletedMetricIDs, kind, start)
                    try ensureCurrentSync(generation)
                    progress?.counts.created += result.createdCount
                    progress?.counts.replayed += result.replayedCount
                    progress?.counts.removed += result.deletedCount
                    progress?.counts.unmatched += batch.deletedMetricIDs.count - result.deletedCount
                    if let end = batch.metrics.map(\.endedAt).max(),
                       let date = try? Date(end, strategy: .iso8601.time(includingFractionalSeconds: true)) {
                        let latest = max(progress?.latestSample ?? date, date)
                        progress?.latestSample = latest
                    }
                }

                if batch.hasMore && (batch.nextAnchor == nil || batch.nextAnchor == anchor) {
                    throw HealthMetricAPIError.invalidResponse
                }
                if let nextAnchor = batch.nextAnchor {
                    try ensureCurrentSync(generation)
                    healthSyncStore.saveAnchor(nextAnchor, for: kind)
                    anchor = nextAnchor
                }
                hasMore = batch.hasMore
            } while hasMore
        }
    }

    private func ensureCurrentSync(_ generation: Int) throws {
        guard generation == syncGeneration else {
            throw CancellationError()
        }
    }
}
