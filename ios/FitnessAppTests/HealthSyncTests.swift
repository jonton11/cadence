import HealthKit
import XCTest
@testable import FitnessApp

final class HealthSyncTests: XCTestCase {
    func testOnlyOuraWorkoutsAreAccepted() {
        XCTAssertNil(HealthKitClient.ouraType(source: "com.apple.Health", activity: .basketball))
        XCTAssertNil(HealthKitClient.ouraType(source: "com.ouraring.oura.other", activity: .walking))
        XCTAssertEqual(HealthKitClient.ouraType(source: "com.ouraring.oura", activity: .basketball), "Basketball")
        XCTAssertEqual(HealthKitClient.ouraType(source: "com.ouraring.oura", activity: .underwaterDiving), "Underwater diving")
        XCTAssertEqual(HealthKitClient.ouraType(source: "com.ouraring.oura", activity: .badminton), "Badminton")
        for type in [HKWorkoutActivityType.traditionalStrengthTraining, .functionalStrengthTraining] {
            XCTAssertEqual(HealthKitClient.ouraType(source: "com.ouraring.oura", activity: type), "Strength training")
        }
    }

    @MainActor
    func testLegacyQueueKeepsOtherSeparateFromDifferentImportedSportsAcrossRelaunch() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let id = UUID()
        let old = """
        [{"id":"\(id.uuidString)","date":3600,"notes":"Movement drill","pending":true,
        "movement":"other","endedAt":5400,"focusTags":["Balance"]}]
        """
        try database.save(Data(old.utf8), forKey: "rest_days:offline")
        let offline = ActivityJournal(database: database, scope: "offline") { _ in throw URLError(.notConnectedToInternet) }
        let start = Date(timeIntervalSinceReferenceDate: 3600)
        let sports = ["Underwater diving", "Trail skating"].map {
            OuraWorkout(id: UUID(), workoutType: $0, startedAt: start.apiTimestamp,
                        endedAt: start.addingTimeInterval(1800).apiTimestamp, durationSeconds: 1800)
        }
        try offline.importWorkouts(sports + sports)
        await offline.sync()
        XCTAssertEqual(Set(offline.entries.map(\.kind.rawValue)), ["other", "underwater_diving", "trail_skating"])
        XCTAssertTrue(offline.hasPending)

        let restored = ActivityJournal(database: database, scope: "offline") { payload in
            Activity(id: payload.id, kind: payload.kind, startedAt: payload.startedAt, endedAt: payload.endedAt,
                     notes: payload.notes, focusTags: payload.focusTags, source: payload.oura == nil ? .manual : .oura,
                     createdAt: "", updatedAt: "", oura: payload.oura)
        }
        await restored.sync()
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.entries.count, 3)
        let manual = try XCTUnwrap(restored.entries.first { $0.id == id })
        XCTAssertEqual(manual.notes, "Movement drill")
        XCTAssertEqual(manual.focusTags, ["Balance"])
        XCTAssertEqual(manual.date, start)
        XCTAssertEqual(Set(restored.entries.compactMap(\.oura?.id)), Set(sports.map(\.id)))
    }

    @MainActor
    func testOuraOptInCheckpointsPagesOfflineAndRestoresWithManualNotes() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        store.setEnabled(true)
        let now = Date()
        let expected = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now))
        let start = now.addingTimeInterval(-3600)
        let game = OuraWorkout(id: UUID(), workoutType: "Basketball", startedAt: start.apiTimestamp,
                               endedAt: now.apiTimestamp, durationSeconds: 3600, averageBPM: 144)
        let client = HealthKitClient(
            isAvailable: { true }, requestAuthorization: { XCTFail() },
            changes: { _, _, _ in throw URLError(.notConnectedToInternet) },
            requestWorkouts: { XCTAssertFalse(store.ouraEnabled) },
            workoutChanges: { anchor, date in
                XCTAssertTrue(store.ouraEnabled)
                XCTAssertEqual(date, expected)
                if anchor == nil { return OuraBatch(workouts: [game], nextAnchor: Data([1]), hasMore: true) }
                XCTAssertEqual(anchor, Data([1]))
                return OuraBatch(workouts: [game], nextAnchor: Data([2]), hasMore: false)
            }
        )
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let offline = ActivityJournal(database: database, scope: "owner") { _ in throw URLError(.notConnectedToInternet) }
        let draft = ActivityDraft(kind: .basketball, startedAt: start.addingTimeInterval(-120),
                                  endedAt: now, notes: "Pickup", focusTags: "Legs")
        XCTAssertNil(offline.record(draft))
        let vm = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store, journal: offline, now: { now })
        await vm.syncIfEnabled()
        XCTAssertNil(store.ouraAnchor)
        await vm.setOuraEnabled(true)
        await offline.sync()
        XCTAssertEqual(store.ouraAnchor, Data([2]))
        XCTAssertEqual(offline.entries.map(\.id), [game.id])
        XCTAssertEqual(offline.entries.first?.notes, "Pickup")
        XCTAssertTrue(offline.hasPending)
        var uploaded = Set<UUID>()
        let restored = ActivityJournal(database: database, scope: "owner") { payload in
            uploaded.insert(payload.id)
            return Activity(id: payload.id, kind: payload.kind, startedAt: payload.startedAt, endedAt: payload.endedAt,
                            notes: payload.notes, focusTags: payload.focusTags, source: payload.oura == nil ? .manual : .oura,
                            createdAt: "", updatedAt: "", oura: payload.oura)
        }
        XCTAssertEqual(restored.entries, offline.entries)
        await restored.sync()
        XCTAssertEqual(uploaded, [draft.id, game.id])
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.entries.first?.focusTags, ["Legs"])
        XCTAssertEqual(restored.entries.first?.oura, game)
        XCTAssertEqual(store.ouraStart(now: now.addingTimeInterval(60 * 86400)), expected)
        vm.resetForCredentialChange()
        XCTAssertNil(store.ouraAnchor)
        XCTAssertFalse(store.ouraEnabled)
    }

    @MainActor
    func testOuraReadDoesNotCheckpointIfJournalCannotBeOpened() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        store.setEnabled(true)
        store.ouraEnabled = true
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        try database.save(Data([1]), forKey: "rest_days:owner")
        let journal = ActivityJournal(database: database, scope: "owner") { _ in throw URLError(.notConnectedToInternet) }
        let client = HealthKitClient(isAvailable: { true }, requestAuthorization: {},
            changes: { _, _, _ in throw URLError(.notConnectedToInternet) },
            workoutChanges: { _, _ in OuraBatch(workouts: [], nextAnchor: Data([1]), hasMore: false) })
        let vm = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store, journal: journal)
        await vm.syncIfEnabled()
        XCTAssertNotNil(vm.workoutError)
        XCTAssertNil(store.ouraAnchor)
    }

    func testNutritionIncludesLaterMealsButExcludesNextMidnightOnShortDay() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Vancouver"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 8)))
        let day = try XCTUnwrap(TodayNutrition.day(now: now, calendar: cal))
        XCTAssertEqual(day.duration, 23 * 3600)
        XCTAssertTrue((day.start..<day.end).contains(now.addingTimeInterval(9 * 3600)))
        XCTAssertEqual(day.end, cal.date(from: DateComponents(year: 2026, month: 3, day: 9)))
    }

    func testNutritionDistinguishesPartialAndZeroReadingsFromNoFoodData() {
        XCTAssertFalse(TodayNutrition().hasData)
        XCTAssertTrue(TodayNutrition(calories: 0).hasData)
        XCTAssertTrue(TodayNutrition(protein: 22.4).hasData)
        XCTAssertEqual(HealthMetricKind.nutrition.map { $0.unit }, ["kcal", "g", "g", "g"])
    }

    @MainActor
    func testNutritionOptInRetriesUnconfirmedSamplesAfterOfflineRelaunch() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        store.setEnabled(true)
        let now = Date()
        let oldStart = store.importStart(for: .steps, now: now.addingTimeInterval(-90 * 86400))
        let expected = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now))
        let meal = HealthMetricUpload(id: UUID(), kind: .protein, value: 24.5, unit: "g",
                                     startedAt: "2026-12-10T14:00:00Z", endedAt: "2026-12-10T14:00:00Z")
        let client = HealthKitClient(
            isAvailable: { true },
            requestAuthorization: { XCTFail("Already authorized for the standard types") },
            changes: { kind, anchor, start in
                if HealthMetricKind.nutrition.contains(kind) {
                    XCTAssertTrue(store.nutritionEnabled)
                    XCTAssertEqual(start, expected)
                }
                if kind == .steps { XCTAssertEqual(start, oldStart) }
                let meals = kind == .protein && anchor == nil ? [meal] : []
                return HealthSampleBatch(metrics: meals, deletedMetricIDs: [], nextAnchor: Data([1]), hasMore: false)
            },
            requestNutrition: { XCTAssertFalse(store.nutritionEnabled) }
        )
        let offline = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store, ingestMetrics: { _, _, _, _ in
            throw URLError(.notConnectedToInternet)
        }, now: { now })
        await offline.syncIfEnabled()
        XCTAssertFalse(offline.nutritionEnabled)
        XCTAssertNil(store.anchor(for: .dietaryEnergy))
        await offline.setNutritionEnabled(true)
        XCTAssertTrue(offline.nutritionEnabled)
        XCTAssertNil(offline.errorMessage)
        XCTAssertTrue(offline.waitingForServer)
        XCTAssertEqual(offline.statusText, "Waiting for Mac")
        offline.pause()
        XCTAssertFalse(offline.waitingForServer)
        XCTAssertEqual(store.anchor(for: .dietaryEnergy), Data([1]))
        XCTAssertNil(store.anchor(for: .protein))

        let resumed = HealthSyncViewModel(healthKitClient: client, healthSyncStore: HealthSyncStore(defaults: defaults),
            ingestMetrics: { metrics, _, kind, start in
                XCTAssertEqual(kind, .protein)
                XCTAssertEqual(metrics, [meal])
                XCTAssertEqual(start, expected)
                XCTAssertNil(store.anchor(for: .protein))
                return HealthMetricIngestionResult(metrics: [], createdCount: 1, replayedCount: 0, deletedCount: 0)
            }, now: { now.addingTimeInterval(10 * 86400) })
        await resumed.syncIfEnabled()
        XCTAssertEqual(store.anchor(for: .protein), Data([1]))
        await resumed.syncNow()
        XCTAssertNil(resumed.errorMessage)
        await resumed.setNutritionEnabled(false)
        XCTAssertEqual(resumed.syncKinds, HealthMetricKind.standard)
        XCTAssertEqual(store.anchor(for: .protein), Data([1]))
        resumed.resetForCredentialChange()
        XCTAssertNil(store.anchor(for: .protein))
        XCTAssertFalse(store.nutritionEnabled)
    }

    func testLastNightCountsOnlyUniqueAsleepTimeWithinLocalWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Vancouver"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 9)))
        let window = try XCTUnwrap(TodayHealth.sleepWindow(now: morning, calendar: calendar))
        XCTAssertEqual(window.duration, 14 * 3600) // Spring forward
        XCTAssertEqual(window.end, morning)
        let later = try XCTUnwrap(TodayHealth.sleepWindow(now: morning.addingTimeInterval(18000), calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: later.end), 12)
        func sample(_ stage: HKCategoryValueSleepAnalysis, _ start: Double, _ end: Double) -> HKCategorySample {
            HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: stage.rawValue,
                             start: window.start.addingTimeInterval(start * 3600),
                             end: window.start.addingTimeInterval(end * 3600))
        }
        let ignored = [sample(.inBed, 0, 14), sample(.awake, 8, 9)]
        XCTAssertNil(TodayHealth.minutesAsleep(ignored, in: window))
        let slept = [sample(.asleepCore, 5, 8), sample(.asleepDeep, 6, 7), sample(.asleepUnspecified, -1, 6),
                     sample(.asleepREM, 13, 15)]
        XCTAssertEqual(TodayHealth.minutesAsleep(ignored + slept, in: window), 9 * 60)
    }

    func testBackfillWindowSurvivesRelaunchAndTimeOffline() throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        defaults.set(Data([1]), forKey: "fitness.health-sync.anchor.steps")
        defaults.set(Data([2]), forKey: "fitness.health-sync.anchor.body_weight")
        let store = HealthSyncStore(defaults: defaults)
        XCTAssertNil(store.anchor(for: .steps))
        XCTAssertEqual(store.anchor(for: .bodyWeight), Data([2]))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Vancouver"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 30, hour: 15)))
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))
        for kind in HealthMetricKind.allCases {
            let full = kind == .bodyWeight || kind == .bodyFatPercentage
            XCTAssertEqual(store.importStart(for: kind, now: now, calendar: calendar), full ? nil : start)
        }
        store.saveAnchor(Data([3]), for: .steps)
        let resumed = HealthSyncStore(defaults: defaults)
        let later = now.addingTimeInterval(60 * 86400)
        XCTAssertEqual(resumed.importStart(for: .steps, now: later), start)
        XCTAssertEqual(resumed.anchor(for: .steps), Data([3]))
        resumed.reset()
        XCTAssertNil(resumed.anchor(for: .steps))
        XCTAssertNotEqual(resumed.importStart(for: .steps, now: later), start)
    }

    @MainActor
    func testPauseIgnoresLateResultsAndResumesAtConfirmedPage() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        let gate = HealthQueryGate()
        let metric = healthMetricUpload()
        let client = HealthKitClient(
            isAvailable: { true }, requestAuthorization: {},
            changes: { kind, anchor, start in
                if kind == .steps {
                    XCTAssertNotNil(start)
                    if anchor != nil { return await gate.nextBatch() }
                    return HealthSampleBatch(metrics: [metric], deletedMetricIDs: [], nextAnchor: Data([1]), hasMore: true)
                }
                return HealthSampleBatch(metrics: [], deletedMetricIDs: [], nextAnchor: nil, hasMore: false)
            }
        )
        let model = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store) { _, _, _, _ in
            HealthMetricIngestionResult(metrics: [], createdCount: 0, replayedCount: 1, deletedCount: 0)
        }
        let sync = Task { await model.setSyncEnabled(true) }
        await gate.waitUntilSuspended()
        XCTAssertEqual(model.progress?.kind, .steps)
        XCTAssertEqual(model.progress?.confirmed, 1)
        model.pause()
        let last = HealthSampleBatch(metrics: [], deletedMetricIDs: [], nextAnchor: Data([2]), hasMore: false)
        await gate.resume(with: last)
        await sync.value
        XCTAssertEqual(store.anchor(for: .steps), Data([1]))
        XCTAssertNil(store.lastSyncedAt)
        await model.syncIfEnabled()
        XCTAssertFalse(model.isSyncing)
        let resume = Task { await model.syncNow() }
        await gate.waitUntilSuspended()
        model.pause(manual: false)
        await gate.resume(with: last)
        await resume.value
        let foreground = Task { await model.syncIfEnabled() }
        await gate.waitUntilSuspended()
        await gate.resume(with: last)
        await foreground.value
        XCTAssertEqual(store.anchor(for: .steps), Data([2]))
        XCTAssertNotNil(store.lastSyncedAt)
        XCTAssertNil(model.progress)
    }

    func testHealthMetricAPIClientUploadsRailsBatchEnvelope() async throws {
        let requestBox = HealthRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HealthURLProtocolStub.self]
        let client = HealthMetricAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration),
            sessionCookie: "token"
        )
        let metricID = UUID()
        let deletedMetricID = UUID()
        let upload = healthMetricUpload(id: metricID)
        let metric = healthMetric(id: metricID)

        HealthURLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let metrics = try JSONSerialization.jsonObject(with: JSONEncoder().encode([metric]))
            let data = try JSONSerialization.data(withJSONObject: [
                "health_metrics": metrics,
                "meta": ["created": 1, "replayed": 0, "deleted": 1]
            ])
            return (response, data)
        }
        defer {
            HealthURLProtocolStub.requestHandler = nil
        }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let result = try await client.ingest([upload], deleting: [deletedMetricID], kind: .bodyWeight, importStart: start)
        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.healthReadData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let metrics = try XCTUnwrap(body["health_metrics"] as? [[String: Any]])
        let deletedMetricIDs = try XCTUnwrap(body["deleted_health_metric_ids"] as? [String])

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/health_metrics/changes")
        XCTAssertEqual(body["kind"] as? String, "body_weight")
        XCTAssertEqual(body["import_start"] as? String, start.apiTimestamp)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "fitness_session=token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(metrics.first?["id"] as? String, metricID.uuidString)
        XCTAssertEqual(metrics.first?["kind"] as? String, "body_weight")
        XCTAssertEqual(metrics.first?["unit"] as? String, "kg")
        XCTAssertEqual(deletedMetricIDs, [deletedMetricID.uuidString])
        XCTAssertEqual(result.metrics, [metric])
        XCTAssertEqual(result.createdCount, 1)
        XCTAssertEqual(result.replayedCount, 0)
        XCTAssertEqual(result.deletedCount, 1)
    }

    @MainActor
    func testHealthSyncAdvancesAnchorAfterSuccessfulUpload() async throws {
        let recorder = HealthSyncRecorder()
        let defaults = try makeDefaults()
        defer {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        let store = HealthSyncStore(defaults: defaults)
        let anchor = Data([1, 2, 3])
        let metric = healthMetricUpload()
        let deletedMetricID = UUID()
        let syncedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let client = HealthKitClient(
            isAvailable: { true },
            requestAuthorization: {
                await recorder.recordAuthorization()
            },
            changes: { kind, _, _ in
                await recorder.recordQuery(kind)
                return HealthSampleBatch(
                    metrics: kind == .bodyWeight ? [metric] : [],
                    deletedMetricIDs: kind == .bodyWeight ? [deletedMetricID] : [],
                    nextAnchor: kind == .bodyWeight ? anchor : Data(kind.rawValue.utf8),
                    hasMore: false
                )
            }
        )
        let viewModel = HealthSyncViewModel(
            healthKitClient: client,
            healthSyncStore: store,
            ingestMetrics: { metrics, deletedMetricIDs, _, _ in
                await recorder.recordUpload(metrics, deleting: deletedMetricIDs)
                return HealthMetricIngestionResult(
                    metrics: [],
                    createdCount: metrics.count,
                    replayedCount: 0,
                    deletedCount: deletedMetricIDs.count
                )
            },
            now: { syncedAt }
        )

        await viewModel.setSyncEnabled(true)

        let didRequestAuthorization = await recorder.didRequestAuthorization
        let uploadedMetrics = await recorder.uploadedMetrics
        let uploadedDeletedMetricIDs = await recorder.uploadedDeletedMetricIDs
        let queriedKinds = await recorder.queriedKinds

        XCTAssertTrue(viewModel.isEnabled)
        XCTAssertEqual(viewModel.lastSyncedAt, syncedAt)
        XCTAssertEqual(
            viewModel.confirmationMessage,
            "1 new · 1 removed"
        )
        XCTAssertEqual(store.anchor(for: .bodyWeight), anchor)
        XCTAssertTrue(didRequestAuthorization)
        XCTAssertEqual(uploadedMetrics, [metric])
        XCTAssertEqual(uploadedDeletedMetricIDs, [deletedMetricID])
        XCTAssertEqual(Set(queriedKinds), Set(HealthMetricKind.standard))
    }

    @MainActor
    func testDeletionOnlyPageCarriesWindowAndCountsActualRemovals() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        let start = store.importStart(for: .activeEnergy, now: Date())
        let client = HealthKitClient(
            isAvailable: { true }, requestAuthorization: {},
            changes: { kind, _, _ in
                HealthSampleBatch(metrics: [], deletedMetricIDs: kind == .activeEnergy ? [UUID(), UUID(), UUID()] : [],
                                  nextAnchor: Data([1]), hasMore: false)
            }
        )
        let model = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store) { metrics, ids, kind, lowerBound in
            XCTAssertEqual(kind, .activeEnergy)
            XCTAssertEqual(lowerBound, start)
            XCTAssertTrue(metrics.isEmpty)
            XCTAssertEqual(ids.count, 3)
            return HealthMetricIngestionResult(metrics: [], createdCount: 0, replayedCount: 0, deletedCount: 1)
        }
        await model.setSyncEnabled(true)
        XCTAssertEqual(model.confirmationMessage, "0 new · 1 removed\n2 removal requests skipped (no matching synced sample)")
        XCTAssertEqual(store.anchor(for: .activeEnergy), Data([1]))
    }

    @MainActor
    func testOldServerDoesNotFallBackToUnboundedDeletions() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        store.saveAnchor(Data([1]), for: .steps)
        let client = HealthKitClient(
            isAvailable: { true }, requestAuthorization: {},
            changes: { kind, _, _ in
                HealthSampleBatch(metrics: [], deletedMetricIDs: kind == .steps ? [UUID()] : [],
                                  nextAnchor: Data([2]), hasMore: false)
            }
        )
        let model = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store) { _, _, _, _ in
            throw HealthMetricAPIError.requestFailed(statusCode: 404)
        }
        await model.setSyncEnabled(true)
        XCTAssertEqual(model.errorMessage, "Update the Cadence server to resume Health sync.")
        XCTAssertEqual(store.anchor(for: .steps), Data([1]))
        XCTAssertNil(store.lastSyncedAt)
    }

    @MainActor
    func testWaitingUploadResumesFromSameAnchorWhenMacReturns() async throws {
        let defaults = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }
        let store = HealthSyncStore(defaults: defaults)
        store.setEnabled(true)
        let metric = healthMetricUpload()
        let recorder = RetryAttempts()
        let client = HealthKitClient(isAvailable: { true }, requestAuthorization: {}, changes: { kind, anchor, _ in
            if kind == .bodyWeight { XCTAssertNil(anchor) }
            return HealthSampleBatch(metrics: kind == .bodyWeight ? [metric] : [], deletedMetricIDs: [],
                                     nextAnchor: Data([7]), hasMore: false)
        })
        let model = HealthSyncViewModel(healthKitClient: client, healthSyncStore: store, ingestMetrics: { rows, _, _, _ in
            XCTAssertEqual(rows, [metric])
            if await recorder.next() == 1 { throw URLError(.timedOut) }
            return HealthMetricIngestionResult(metrics: [], createdCount: 1, replayedCount: 0, deletedCount: 0)
        })
        await model.syncIfEnabled()
        XCTAssertTrue(model.waitingForServer)
        XCTAssertNil(store.anchor(for: .bodyWeight))
        await model.retryWhileWaiting { delay in
            XCTAssertEqual(delay, .seconds(30))
            if delay != .seconds(30) { throw CancellationError() }
        }
        XCTAssertFalse(model.waitingForServer)
        XCTAssertEqual(store.anchor(for: .bodyWeight), Data([7]))
        XCTAssertNotNil(model.lastSyncedAt)
    }

    @MainActor
    func testHealthSyncKeepsAnchorWhenUploadFails() async throws {
        let defaults = try makeDefaults()
        defer {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        let store = HealthSyncStore(defaults: defaults)
        let metric = healthMetricUpload()
        let client = HealthKitClient(
            isAvailable: { true },
            requestAuthorization: {},
            changes: { kind, _, _ in
                HealthSampleBatch(
                    metrics: kind == .bodyWeight ? [metric] : [],
                    deletedMetricIDs: [],
                    nextAnchor: Data([9]),
                    hasMore: false
                )
            }
        )
        let viewModel = HealthSyncViewModel(
            healthKitClient: client,
            healthSyncStore: store,
            ingestMetrics: { _, _, _, _ in throw HealthSyncTestError.uploadFailed }
        )

        await viewModel.setSyncEnabled(true)

        XCTAssertTrue(viewModel.isEnabled)
        XCTAssertNil(store.anchor(for: .bodyWeight))
        XCTAssertEqual(viewModel.errorMessage, "Health sync failed. Try again.")
        XCTAssertNil(viewModel.lastSyncedAt)
    }

    @MainActor
    func testSignOutResetsHealthSyncConsentAndProgress() async throws {
        let defaults = try makeDefaults()
        defer {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        let store = HealthSyncStore(defaults: defaults)
        let anchor = Data([4, 5, 6])
        let syncedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store.setEnabled(true)
        store.saveAnchor(anchor, for: .bodyWeight)
        store.saveLastSyncedAt(syncedAt)
        let viewModel = HealthSyncViewModel(
            healthKitClient: HealthKitClient(
                isAvailable: { true },
                requestAuthorization: {},
                changes: { _, _, _ in
                    HealthSampleBatch(
                        metrics: [],
                        deletedMetricIDs: [],
                        nextAnchor: nil,
                        hasMore: false
                    )
                }
            ),
            healthSyncStore: store
        )
        let existingCredentials = APICredentials(
            serverURL: URL(string: "https://fitness.example")!,
            secret: .sessionCookie("existing")
        )
        let connectionSettings = ConnectionSettingsViewModel(
            client: .stubbed,
            loadCredentials: { existingCredentials },
            saveCredentials: { _ in },
            clearCredentials: {}
        )
        connectionSettings.onCredentialsChange = {
            viewModel.resetForCredentialChange()
        }

        await connectionSettings.signOut()

        XCTAssertFalse(connectionSettings.hasCredentials)
        XCTAssertFalse(viewModel.isEnabled)
        XCTAssertNil(viewModel.lastSyncedAt)
        XCTAssertFalse(store.isEnabled)
        XCTAssertNil(store.anchor(for: .bodyWeight))
        XCTAssertNil(store.lastSyncedAt)
    }

    @MainActor
    func testSignOutInvalidatesASuspendedHealthSync() async throws {
        let defaults = try makeDefaults()
        defer {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        let store = HealthSyncStore(defaults: defaults)
        let gate = HealthQueryGate()
        let recorder = HealthSyncRecorder()
        let metric = healthMetricUpload()
        let anchor = Data([7, 8, 9])
        let client = HealthKitClient(
            isAvailable: { true },
            requestAuthorization: {},
            changes: { _, _, _ in
                await gate.nextBatch()
            }
        )
        let viewModel = HealthSyncViewModel(
            healthKitClient: client,
            healthSyncStore: store,
            ingestMetrics: { metrics, deletedMetricIDs, _, _ in
                await recorder.recordUpload(metrics, deleting: deletedMetricIDs)
                return HealthMetricIngestionResult(
                    metrics: [],
                    createdCount: metrics.count,
                    replayedCount: 0,
                    deletedCount: deletedMetricIDs.count
                )
            }
        )
        let connectionSettings = ConnectionSettingsViewModel(
            client: .stubbed,
            loadCredentials: {
                APICredentials(
                    serverURL: URL(string: "https://fitness.example")!,
                    secret: .sessionCookie("existing")
                )
            },
            saveCredentials: { _ in },
            clearCredentials: {}
        )
        connectionSettings.onCredentialsChange = {
            viewModel.resetForCredentialChange()
        }

        let syncTask = Task {
            await viewModel.setSyncEnabled(true)
        }
        await gate.waitUntilSuspended()
        XCTAssertTrue(viewModel.isSyncing)

        await connectionSettings.signOut()
        await gate.resume(
            with: HealthSampleBatch(
                metrics: [metric],
                deletedMetricIDs: [],
                nextAnchor: anchor,
                hasMore: false
            )
        )
        await syncTask.value

        let uploadedMetrics = await recorder.uploadedMetrics
        XCTAssertTrue(uploadedMetrics.isEmpty)
        XCTAssertFalse(viewModel.isEnabled)
        XCTAssertFalse(viewModel.isSyncing)
        XCTAssertNil(viewModel.lastSyncedAt)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNil(store.anchor(for: .bodyWeight))
        XCTAssertNil(store.lastSyncedAt)
    }

    private var defaultsSuiteName: String {
        "HealthSyncTests"
    }

    private func makeDefaults() throws -> UserDefaults {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        return defaults
    }

    private func healthMetricUpload(id: UUID = UUID()) -> HealthMetricUpload {
        HealthMetricUpload(
            id: id,
            kind: .bodyWeight,
            value: 82.4,
            unit: "kg",
            startedAt: "2026-10-10T08:00:00.000Z",
            endedAt: "2026-10-10T08:00:00.000Z"
        )
    }

    private func healthMetric(id: UUID) -> HealthMetric {
        HealthMetric(
            id: id,
            kind: .bodyWeight,
            value: 82.4,
            unit: "kg",
            startedAt: "2026-10-10T08:00:00.000Z",
            endedAt: "2026-10-10T08:00:00.000Z",
            source: "healthkit",
            createdAt: "2026-10-10T08:01:00.000Z",
            updatedAt: "2026-10-10T08:01:00.000Z"
        )
    }
}

private enum HealthSyncTestError: Error {
    case uploadFailed
}

private actor HealthSyncRecorder {
    private(set) var didRequestAuthorization = false
    private(set) var queriedKinds: [HealthMetricKind] = []
    private(set) var uploadedMetrics: [HealthMetricUpload] = []
    private(set) var uploadedDeletedMetricIDs: [UUID] = []

    func recordAuthorization() {
        didRequestAuthorization = true
    }

    func recordQuery(_ kind: HealthMetricKind) {
        queriedKinds.append(kind)
    }

    func recordUpload(_ metrics: [HealthMetricUpload], deleting deletedMetricIDs: [UUID]) {
        uploadedMetrics.append(contentsOf: metrics)
        uploadedDeletedMetricIDs.append(contentsOf: deletedMetricIDs)
    }
}

private actor HealthQueryGate {
    private var continuation: CheckedContinuation<HealthSampleBatch, Never>?

    func nextBatch() async -> HealthSampleBatch {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilSuspended() async {
        while continuation == nil {
            await Task.yield()
        }
    }

    func resume(with batch: HealthSampleBatch) {
        continuation?.resume(returning: batch)
        continuation = nil
    }
}

private final class HealthRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?

    var request: URLRequest? {
        get {
            lock.withHealthLock { storedRequest }
        }
        set {
            lock.withHealthLock { storedRequest = newValue }
        }
    }
}

private final class HealthURLProtocolStub: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension NSLock {
    func withHealthLock<Result>(_ body: () -> Result) -> Result {
        lock()
        defer {
            unlock()
        }
        return body()
    }
}

private extension InputStream {
    func healthReadData() throws -> Data {
        open()
        defer {
            close()
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while hasBytesAvailable {
            let bytesRead = read(&buffer, maxLength: buffer.count)
            if bytesRead > 0 {
                data.append(buffer, count: bytesRead)
            } else if bytesRead < 0 {
                throw streamError ?? URLError(.cannotDecodeRawData)
            } else {
                break
            }
        }
        return data
    }
}

private actor RetryAttempts {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}
