import SwiftUI
import XCTest
@testable import FitnessApp

final class FitnessAppTests: XCTestCase {
    @MainActor
    private func editableWorkout() throws -> (ActiveWorkoutViewModel, ActiveWorkoutStore, LibrarySync) {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        let record = Exercise(id: template.slots[0].defaultExerciseID, name: "Back Squat", primaryMuscleGroup: "Legs",
                              secondaryMuscleGroups: ["Glutes"], loadType: .lb, notes: "Rack 3",
                              externalURL: "https://example.com/squat", createdAt: "", updatedAt: "", lockVersion: 4)
        let library = LibrarySync(store: .init(database: database), upload: { _ in throw URLError(.notConnectedToInternet) })
        try library.commit(.init(templates: [template], exercises: [record]))
        try store.save(.init(session: draft.session, workoutTemplate: template,
                             pendingSessionCreation: .init(payload: draft.payload)))
        let vm = ActiveWorkoutViewModel(session: draft.session, store: store, library: library,
                                        createWorkoutSession: { _ in throw URLError(.notConnectedToInternet) })
        return (vm, store, library)
    }

    @MainActor
    func testExerciseUnitEditSurvivesOfflineRelaunchAndReplaysBeforeResults() async throws {
        let (vm, store, library) = try editableWorkout()
        let original = vm.session
        let creation = try XCTUnwrap(store.loadActive()?.pendingSessionCreation)
        let row = original.exercises[0]
        let edit = try XCTUnwrap(vm.editDetails(for: row))
        XCTAssertTrue(edit.canChangeUnit)
        var form = ExerciseFormState(exercise: edit.original)
        form.notes = "Seat 4"
        form.loadType = .machineStack
        XCTAssertTrue(vm.saveExercise(form, edit: edit))
        let pending = vm.session.exercises[0]
        XCTAssertEqual(pending.selectedExercise.loadType, .machineStack)
        XCTAssertNil(pending.plannedWorkingLoadValue)
        XCTAssertNil(pending.workoutSessionSets[0].plannedLoadValue)
        XCTAssertTrue(vm.record(set: pending.workoutSessionSets[0], exerciseID: row.id, reps: 7, load: 3))
        await vm.retryPendingSync()
        let queued = try XCTUnwrap(store.loadActive())
        XCTAssertEqual(queued.pendingSessionCreation, creation)
        XCTAssertEqual(queued.pendingSwapIDs, [row.id])
        let next = try WorkoutSessionDraft(template: XCTUnwrap(library.snapshot().templates.first))
        XCTAssertEqual(next.session.exercises[0].selectedExercise.loadType, .machineStack)
        XCTAssertNil(next.session.exercises[0].workoutSessionSets[0].plannedLoadValue)
        XCTAssertNil(next.session.exercises[0].progressionIncrement)

        var order: [String] = []
        let online = LibrarySync(store: library.store, upload: { change in
            order.append("edit")
            XCTAssertEqual(change.payload.lockVersion, 4)
            XCTAssertEqual(change.payload.externalURL, "https://example.com/squat")
            XCTAssertEqual(change.payload.secondaryMuscleGroups, ["Glutes"])
            return change.exercise
        })
        let reopened = ActiveWorkoutViewModel(session: original, store: store, library: online,
            createWorkoutSession: { payload in
                order.append("start")
                XCTAssertEqual(payload, creation.payload)
                return original
            }, updateWorkoutSessionExercise: { id, payload in
                order.append("unit")
                XCTAssertEqual(id, row.id)
                XCTAssertEqual(payload.selectedExerciseLoadType, .machineStack)
                XCTAssertEqual(payload.workoutTemplateExerciseOptionID, row.workoutTemplateExerciseOptionID)
                var response = pending
                response.workoutSessionSets[0].lockVersion = 1
                return response
            }, updateWorkoutSessionSet: { _, payload in
                order.append("set")
                XCTAssertEqual(payload.actualLoadValue, 3)
                XCTAssertEqual(payload.lockVersion, 1)
                return queued.session.exercises[0].workoutSessionSets[0]
            })
        XCTAssertEqual(reopened.definitions[row.selectedExerciseID]?.notes, "Seat 4")
        await reopened.retryPendingSync()
        XCTAssertEqual(order, ["edit", "start", "unit", "set"])
        XCTAssertEqual(try store.loadActive()?.hasUnsentChanges, false)
        XCTAssertEqual(reopened.session.exercises[0].workoutSessionSets[0].actualLoadValue, 3)
    }

    @MainActor
    func testEditingOfflinePlanAfterUnitChangeDoesNotReviveOldTargets() throws {
        let (vm, _, library) = try editableWorkout()
        let edit = try XCTUnwrap(vm.editDetails(for: vm.session.exercises[0]))
        var form = ExerciseFormState(exercise: edit.original)
        form.loadType = .machineStack
        XCTAssertTrue(vm.saveExercise(form, edit: edit))
        let state = try library.snapshot()
        let plan = try XCTUnwrap(state.templates.first)
        var update = WorkoutTemplateFormState(template: plan)
        update.name = "Leg day"
        let renamed = try WorkoutTemplate.local(update, original: plan, exercises: state.exercises)
        XCTAssertEqual(renamed.slots[0].exerciseOptions[0].plannedSessionSets, [])
        update.slots[0].options[0].startingLoadValue = "4"
        let changed = try WorkoutTemplate.local(update, original: renamed, exercises: state.exercises)
        let next = try WorkoutSessionDraft(template: changed).session.exercises[0]
        XCTAssertEqual(next.plannedWorkingLoadValue, 4)
        XCTAssertEqual(next.workoutSessionSets[0].plannedLoadValue, 4)
        XCTAssertNil(next.progressionIncrement)
    }

    @MainActor
    func testOfflineUnitMismatchKeepsResultsQueued() async throws {
        let (vm, store, library) = try editableWorkout()
        let original = vm.session
        let row = original.exercises[0]
        let edit = try XCTUnwrap(vm.editDetails(for: row))
        var form = ExerciseFormState(exercise: edit.original)
        form.loadType = .machineStack
        XCTAssertTrue(vm.saveExercise(form, edit: edit))
        XCTAssertTrue(vm.record(set: vm.session.exercises[0].workoutSessionSets[0], exerciseID: row.id, reps: 8, load: 4))
        await vm.retryPendingSync()
        let reopened = ActiveWorkoutViewModel(session: original, store: store, library: library,
            createWorkoutSession: { _ in original },
            updateWorkoutSessionExercise: { _, _ in row },
            updateWorkoutSessionSet: { _, _ in
                XCTFail("Cannot upload stack results against a pound session")
                throw URLError(.badServerResponse)
            })
        await reopened.retryPendingSync()
        let queued = try XCTUnwrap(store.loadActive())
        XCTAssertNil(queued.pendingSessionCreation)
        XCTAssertEqual(queued.pendingSwapIDs, [row.id])
        XCTAssertEqual(queued.pendingSetUpdates.count, 1)
        XCTAssertEqual(queued.session.exercises[0].selectedExercise.loadType, .machineStack)
        XCTAssertEqual(queued.session.exercises[0].workoutSessionSets[0].actualLoadValue, 4)
    }

    @MainActor
    func testExerciseEditAfterLoggingKeepsResultsRestAndHistoryInOriginalUnits() throws {
        let (vm, store, library) = try editableWorkout()
        var history = workoutSessionFixture()
        history.status = .completed
        try store.rememberCompleted([history])
        let row = vm.session.exercises[0]
        XCTAssertTrue(vm.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 0, load: 70))
        let prior = try XCTUnwrap(store.loadActive())
        let rest = vm.restEndsAt
        let edit = try XCTUnwrap(vm.editDetails(for: vm.session.exercises[0]))
        XCTAssertFalse(edit.canChangeUnit)
        var form = ExerciseFormState(exercise: edit.original)
        form.notes = "Seat 5"
        form.loadType = .machineStack
        XCTAssertTrue(vm.saveExercise(form, edit: edit))
        let after = try XCTUnwrap(store.loadActive())
        XCTAssertEqual(prior.session, after.session)
        XCTAssertEqual(prior.pendingSetUpdates, after.pendingSetUpdates)
        XCTAssertTrue(after.pendingSwapIDs.isEmpty)
        XCTAssertEqual(store.rest(for: after.session, at: .now)?.endsAt, rest)
        XCTAssertEqual(try store.cachedSessions(), [history])
        XCTAssertEqual(try library.snapshot().exercises.first?.loadType, .machineStack)
        XCTAssertEqual(vm.definitions[row.selectedExerciseID]?.notes, "Seat 5")
    }

    @MainActor
    func testStaleExerciseEditorCannotReplaceANewerOfflineEdit() throws {
        let (vm, store, library) = try editableWorkout()
        let edit = try XCTUnwrap(vm.editDetails(for: vm.session.exercises[0]))
        var form = ExerciseFormState(exercise: edit.original)
        form.notes = "Newer setting"
        _ = try library.save(form, editing: edit.original)
        form.notes = "Stale setting"
        XCTAssertFalse(vm.saveExercise(form, edit: edit))
        XCTAssertEqual(try library.snapshot().exercises.first?.notes, "Newer setting")
        XCTAssertEqual(try store.loadActive()?.session, vm.session)
    }

    @MainActor
    func testOfflineExerciseEditsSurviveRefreshAndReplayInOrder() async throws {
        let store = WorkoutConfigurationStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true))
        let offline = LibrarySync(store: store, upload: { _ in throw URLError(.notConnectedToInternet) })
        var form = ExerciseFormState()
        form.name = "Row"
        let row = try offline.save(form)
        form.name = "Seated row"
        _ = try offline.save(form, editing: row)
        await offline.retry()
        var state = try offline.snapshot()
        state.refreshExercises([])
        try offline.commit(state)
        XCTAssertEqual(try store.load()?.exercises.map(\.name), ["Seated row"])
        var creates = [Bool]()
        let online = LibrarySync(store: store, upload: { change in
            creates.append(change.isNew)
            XCTAssertEqual(change.exercise.id, row.id)
            if !change.isNew { XCTAssertEqual(change.payload.lockVersion, 3) }
            var saved = change.exercise
            saved.lockVersion = 3
            return saved
        })
        await online.retry()
        await online.retry()
        XCTAssertEqual(creates, [true, false])
        XCTAssertEqual(try online.snapshot().exerciseChanges?.count, 0)
        XCTAssertEqual(try online.snapshot().exercises.first?.name, "Seated row")
    }

    @MainActor
    func testExerciseConflictRetainsDraftUntilUserReviews() async throws {
        let store = WorkoutConfigurationStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true))
        let library = LibrarySync(store: store, upload: { change in
            var remote = change.exercise
            remote.name = "Mac edit"
            remote.lockVersion = 5
            return remote
        })
        var form = ExerciseFormState()
        form.name = "Phone edit"
        let local = try library.save(form)
        await library.retry()
        let conflict = try XCTUnwrap(library.snapshot().exerciseChanges?.first?.conflict)
        XCTAssertEqual(conflict.name, "Mac edit")
        XCTAssertEqual(try library.snapshot().exercises, [local])
        XCTAssertThrowsError(try library.save(form, editing: local))
        _ = try library.save(form, editing: local, resolving: conflict)
        XCTAssertEqual(try library.snapshot().exerciseChanges?.first?.payload.lockVersion, 5)
    }

    @MainActor
    func testContentViewInitializes() {
        _ = ContentView()
    }

    func testAppearancePreferencesMapToColorSchemes() {
        XCTAssertNil(AppearancePreference.system.colorScheme)
        XCTAssertEqual(AppearancePreference.light.colorScheme, .light)
        XCTAssertEqual(AppearancePreference.dark.colorScheme, .dark)
        XCTAssertEqual(
            AppearancePreference.allCases.map(\.title),
            ["System", "Light", "Dark"]
        )
    }

    func testArchiveRequestsPatchOnlyStatusAndVersionIncludingExplicitNull() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        let session = URLSession(configuration: config)
        let url = try XCTUnwrap(URL(string: "https://fitness.example"))
        let routine = routineFixture()
        let exercise = routine.items[0].exercise
        let plan = offlineWorkoutTemplateFixture()
        defer { URLProtocolStub.requestHandler = nil }
        for date in ["2026-10-10T12:00:00Z", nil] {
            func check<T: Encodable>(_ key: String, _ id: UUID, _ row: T, _ version: Int) {
                URLProtocolStub.requestHandler = { request in
                    let url = try XCTUnwrap(request.url)
                    XCTAssertEqual(request.httpMethod, "PATCH")
                    XCTAssertEqual(url.path.lowercased(), "/api/v1/\(key)s/\(id)".lowercased())
                    let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
                    let patch = try XCTUnwrap(body[key])
                    XCTAssertEqual(Set(patch.keys), ["archived_at", "lock_version"])
                    XCTAssertEqual(patch["lock_version"] as? Int, version)
                    if let date { XCTAssertEqual(patch["archived_at"] as? String, date) }
                    else { XCTAssertTrue(patch["archived_at"] is NSNull) }
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            try JSONEncoder().encode([key: row]))
                }
            }
            var movement = exercise
            movement.archivedAt = date
            check("exercise", exercise.id, movement, exercise.lockVersion)
            _ = try await ExerciseAPIClient(baseURL: url, session: session).upload(
                .init(exercise: movement, isNew: false, archiveOnly: true))
            var workout = plan
            workout.archivedAt = date
            check("workout_template", plan.id, workout, plan.lockVersion)
            _ = try await WorkoutTemplateAPIClient(baseURL: url, session: session).uploadPlan(
                .archive(.init(id: plan.id, lock_version: plan.lockVersion), date))
            var saved = routine
            saved.archivedAt = date
            check("routine", routine.id, saved, routine.lockVersion)
            _ = try await RoutineAPIClient(baseURL: url, session: session).archive(routine, at: date)
        }
    }

    @MainActor
    func testOfflineExerciseArchiveWaitsForSwapAndPreservesSetsAndPlans() async throws {
        let (model, store, library) = try editableWorkout()
        let row = model.session.exercises[0]
        XCTAssertTrue(model.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 7, load: 65))
        await model.retryPendingSync()
        var active = try XCTUnwrap(store.loadActive())
        active.pendingSwapIDs.insert(row.id)
        try store.save(active)
        let before = try library.snapshot()
        let exercise = before.exercises[0]
        try library.setArchived(true, exercise: exercise)
        var saved = try library.snapshot()
        saved.refreshExercises(before.exercises)
        try library.commit(saved)
        XCTAssertTrue(saved.activeExercises.isEmpty)
        XCTAssertEqual(saved.templates[0].archivedExercise?.id, exercise.id)
        XCTAssertEqual(saved.templates[0].slots[0].exerciseOptions[0].plannedSessionSets,
                       before.templates[0].slots[0].exerciseOptions[0].plannedSessionSets)
        var versions: [Int] = []
        let reopened = LibrarySync(store: library.store, upload: { change in
            XCTAssertEqual(change.archiveOnly, true)
            versions.append(change.exercise.lockVersion)
            var response = change.exercise
            response.lockVersion += 1
            return response
        })
        await reopened.retry()
        XCTAssertTrue(versions.isEmpty)
        XCTAssertEqual(try store.loadActive(), active)
        active.pendingSwapIDs = []
        try store.save(active)
        try reopened.setArchived(false, exercise: saved.exercises[0])
        await reopened.retry()
        XCTAssertEqual(versions, [4, 5])
        XCTAssertFalse(try reopened.snapshot().hasPending)
        XCTAssertEqual(try reopened.snapshot().activeExercises.first?.notes, "Rack 3")
        XCTAssertEqual(try reopened.snapshot().templates, before.templates)
        XCTAssertEqual(try store.loadActive(), active)
    }

    @MainActor
    func testWorkoutArchiveSurvivesRelaunchAndReplaysAfterCreateBeforeRestore() async throws {
        let (model, store, library) = try editableWorkout()
        let active = try XCTUnwrap(store.loadActive())
        var state = try library.snapshot()
        var plan = state.templates[0]
        state.queue(.init(action: .save(.init(plan: plan, original: nil))))
        XCTAssertTrue(state.setArchived(true, templateID: plan.id, now: .now))
        try library.commit(state)
        let offline = WorkoutTemplatesViewModel(activeWorkoutStore: store, configurationStore: library.store)
        XCTAssertTrue(offline.templates.isEmpty)
        XCTAssertEqual(offline.archived.first?.slots, plan.slots)
        XCTAssertFalse(offline.archived[0].canStart)
        XCTAssertEqual(model.session, active.session)
        var reopened = try library.snapshot()
        XCTAssertTrue(reopened.setArchived(false, templateID: plan.id, now: .now))
        try library.commit(reopened)
        var calls: [String] = []
        let online = LibrarySync(store: library.store, uploadPlan: { action in
            XCTAssertEqual(try library.snapshot().activeTemplates.map(\.id), [plan.id])
            switch action {
            case .save: calls.append("create")
            case .archive(let version, let date):
                XCTAssertEqual(version.lock_version, plan.lockVersion)
                plan.archivedAt = date
                calls.append(date == nil ? "restore" : "archive")
            case .order: XCTFail("Unexpected reorder")
            }
            plan.lockVersion += 1
            return [plan]
        })
        await online.retry()
        XCTAssertEqual(calls, ["create", "archive", "restore"])
        XCTAssertFalse(try online.snapshot().hasPending)
        XCTAssertEqual(try online.snapshot().activeTemplates, [plan])
        XCTAssertEqual(try store.loadActive(), active)
    }

    @MainActor
    func testRoutineArchiveKeepsHistoryAndPendingStartAndRestoresWithoutRepinning() async throws {
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "archive")
        let routine = routineFixture()
        let history = routineSessionFixture(status: .completed)
        try store.save(.init(library: [routine], pin: routine.id, recent: [history]))
        var online = false
        var order: [String] = []
        var started: RoutineSession?
        func launch() -> RoutinesViewModel {
            RoutinesViewModel(
                listRoutines: { [routine] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
                startRoutineSession: { _ in
                    guard online else { throw URLError(.notConnectedToInternet) }
                    order.append("start")
                    return try XCTUnwrap(started)
                },
                updateRoutineSessionItem: { _, payload in
                    order.append("set")
                    var item = try XCTUnwrap(started?.items.first)
                    item.setResults = payload.setResults
                    return item
                },
                completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
                routineSessionStartStore: routineSessionStartStore(), store: store,
                archiveRoutine: { row, date in
                    guard online else { throw URLError(.notConnectedToInternet) }
                    var response = row
                    response.archivedAt = date
                    response.lockVersion += 1
                    order.append(date == nil ? "restore" : "archive")
                    return response
                })
        }
        let offline = launch()
        let session = try XCTUnwrap(offline.start(routine: routine))
        started = session
        XCTAssertTrue(offline.record(8, set: 1, itemID: session.items[0].id, in: session.id))
        offline.setArchived(true, routine: routine)
        await offline.sync()
        let reopened = launch()
        await reopened.load()
        await reopened.sync()
        XCTAssertTrue(reopened.routines.isEmpty)
        XCTAssertNil(reopened.pinned)
        XCTAssertTrue(reopened.hasPending)
        XCTAssertEqual(reopened.activeSessions.first?.items[0].setResults?["1"]?.value, 8)
        online = true
        await reopened.sync()
        XCTAssertFalse(reopened.hasPending)
        XCTAssertEqual(order, ["start", "set", "archive"])
        online = false
        reopened.setArchived(false, routine: try XCTUnwrap(reopened.archived.first))
        await reopened.sync()
        let restored = launch()
        XCTAssertEqual(restored.routines.map(\.id), [routine.id])
        XCTAssertNil(restored.pinned)
        online = true
        await restored.sync()
        XCTAssertEqual(order.last, "restore")
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.recent, [history])
        XCTAssertEqual(restored.activeSessions.first?.items[0].setResults?["1"]?.value, 8)
    }

    @MainActor
    func testRestoringLoggingAndRearchivingOfflineReplaysInOrder() async throws {
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "sequence")
        var routine = routineFixture()
        routine.archivedAt = Date.now.apiTimestamp
        try store.save(.init(library: [routine]))
        var order: [String] = []
        var started: RoutineSession?
        let model = RoutinesViewModel(
            listRoutines: { [] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in
                order.append("start")
                return try XCTUnwrap(started)
            },
            updateRoutineSessionItem: { _, payload in
                order.append("set")
                var item = try XCTUnwrap(started?.items.first)
                item.setResults = payload.setResults
                return item
            },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(), store: store,
            archiveRoutine: { row, date in
                order.append(date == nil ? "restore" : "archive")
                var remote = row
                remote.archivedAt = date
                remote.lockVersion += 1
                return remote
            })
        XCTAssertNil(model.start(routine: routine))
        model.setArchived(false, routine: routine)
        let session = try XCTUnwrap(model.start(routine: routine))
        started = session
        XCTAssertTrue(model.record(7, set: 1, itemID: session.items[0].id, in: session.id))
        model.setArchived(true, routine: routine)
        await model.sync()
        XCTAssertEqual(order, ["restore", "start", "set", "archive"])
        XCTAssertEqual(model.archived.first?.lockVersion, routine.lockVersion + 2)
        XCTAssertEqual(model.activeSessions.first?.items[0].setResults?["1"]?.value, 7)
        XCTAssertFalse(model.hasPending)
    }

    @MainActor
    func testArchiveConflictRetriesOnlyStatusWithReviewedVersion() async throws {
        let (_, _, library) = try editableWorkout()
        let exercise = try library.snapshot().exercises[0]
        try library.setArchived(true, exercise: exercise)
        var remote = exercise
        remote.notes = "Updated on Mac"
        remote.lockVersion += 1
        let sync = LibrarySync(store: library.store, upload: { change in
            XCTAssertEqual(change.archiveOnly, true)
            if change.exercise.lockVersion == remote.lockVersion {
                remote.archivedAt = change.exercise.archivedAt
                remote.lockVersion += 1
            }
            return remote
        })
        await sync.retry()
        let blocked = try XCTUnwrap(sync.snapshot().exerciseChanges?.first)
        XCTAssertEqual(blocked.conflict, remote)
        XCTAssertTrue(try sync.snapshot().activeExercises.isEmpty)
        try sync.retryArchive(blocked)
        await sync.retry()
        XCTAssertEqual(try sync.snapshot().exercises.first?.notes, "Updated on Mac")
        XCTAssertNotNil(try sync.snapshot().exercises.first?.archivedAt)
        XCTAssertFalse(try sync.snapshot().hasPending)
    }

    func testExerciseFormPayloadNormalizesSecondaryMuscleGroups() {
        var form = ExerciseFormState()
        form.name = "Cable Lateral Raise"
        form.primaryMuscleGroup = "Shoulders"
        form.secondaryMuscleGroups = "Traps, , Upper back"
        form.loadType = .machineStack
        form.notes = "  "
        form.externalURL = "https://example.com/cable-lateral-raise"

        let payload = form.payload(lockVersion: 4)

        XCTAssertEqual(payload.name, "Cable Lateral Raise")
        XCTAssertEqual(payload.primaryMuscleGroup, "Shoulders")
        XCTAssertEqual(payload.secondaryMuscleGroups, ["Traps", "Upper back"])
        XCTAssertEqual(payload.loadType, .machineStack)
        XCTAssertNil(payload.notes)
        XCTAssertEqual(payload.externalURL, "https://example.com/cable-lateral-raise")
        XCTAssertEqual(payload.lockVersion, 4)
    }

    @MainActor
    func testWorkoutEditorRefreshesAllExercisePagesAndDistinguishesFailureFromEmpty() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let client = ExerciseAPIClient(
            baseURL: URL(string: "https://fitness.example")!, session: URLSession(configuration: configuration)
        )
        let model = WorkoutTemplatesViewModel(exerciseAPIClient: client)
        defer { URLProtocolStub.requestHandler = nil }
        URLProtocolStub.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"exercises":[],"meta":{"total":0}}"#.utf8))
        }
        let empty = await model.refreshExercises()
        XCTAssertEqual(empty, .ready)
        XCTAssertTrue(model.exercises.isEmpty)

        URLProtocolStub.requestHandler = { @Sendable request in
            guard let url = request.url,
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let offset = items.first(where: { $0.name == "offset" })?.value,
                  offset == "0" || offset == "1" else {
                throw URLError(.badURL)
            }
            let name = offset == "0" ? "Bench press" : "Squat"
            let data = Data("""
            {"exercises":[{"id":"\(UUID())","name":"\(name)","primary_muscle_group":"",
              "secondary_muscle_groups":[],"load_type":"lb","created_at":"","updated_at":"","lock_version":0}],
             "meta":{"total":2}}
            """.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let populated = await model.refreshExercises()
        XCTAssertEqual(populated, .ready)
        XCTAssertEqual(model.exercises.map(\.name), ["Bench press", "Squat"])

        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        let unavailable = await model.refreshExercises()
        XCTAssertEqual(unavailable, .offline)
        XCTAssertEqual(model.exercises.map(\.name), ["Bench press", "Squat"])
    }

    func testWorkoutEditorUsesSelectedTemplateForIdentityAndForm() {
        let first = offlineWorkoutTemplateFixture()
        let second = workoutTemplateFixture()
        var editor = EditorDestination.edit(first)
        XCTAssertEqual(editor.id, first.id)
        let form = WorkoutTemplateFormState(template: editor.record)
        XCTAssertEqual(form.name, first.name)
        XCTAssertEqual(form.slots.first?.id, first.slots.first?.id)
        XCTAssertEqual(form.slots.first?.setCount, first.slots.first?.setPrescriptions.count)

        editor = .create
        XCTAssertNil(editor.record)
        XCTAssertTrue(WorkoutTemplateFormState(template: editor.record).slots.isEmpty)

        editor = .edit(second)
        XCTAssertEqual(editor.id, second.id)
        XCTAssertEqual(editor.record, second)
    }

    func testMuscleFilterIncludesSecondaryGroupsAndKeepsLibraryOrder() {
        func exercise(_ primary: String, _ secondary: [String] = []) -> Exercise {
            Exercise(
                id: UUID(), name: "Exercise", primaryMuscleGroup: primary,
                secondaryMuscleGroups: secondary, loadType: .lb, notes: nil, externalURL: nil,
                archivedAt: nil, createdAt: "", updatedAt: "", lockVersion: 0
            )
        }
        let first = exercise("Chest", [" Triceps ", "chest"])
        let unassigned = exercise("  ", [""])
        let second = exercise("", ["Back"])
        let third = exercise("triceps")
        let library = [first, unassigned, second, third]
        XCTAssertEqual(library.swapFilters(preferred: "chest"),
                       [.all, .group("Chest"), .group("Back"), .group("Triceps"), .unassigned])
        XCTAssertEqual(library.swapFilters(preferred: nil), library.muscleGroupFilters)
        XCTAssertEqual(library.muscleGroupFilters, [.all, .group("Back"), .group("Chest"), .group("Triceps"), .unassigned])
        XCTAssertEqual(library.filter(MuscleGroupFilter.group("Triceps").matches), [first, third])
        XCTAssertEqual(library.filter(MuscleGroupFilter.group("Back").matches), [second])
        XCTAssertEqual(library.filter(MuscleGroupFilter.unassigned.matches), [unassigned])
        XCTAssertEqual(library.filter(MuscleGroupFilter.all.matches), library)
        XCTAssertEqual(library.filtered(by: .group("Triceps"), query: " EXER "), [first, third])
        XCTAssertTrue(library.filtered(by: .unassigned, query: "squat").isEmpty)
        XCTAssertEqual(MuscleGroupFilter.all.detail(for: first), "Chest")
        XCTAssertEqual(MuscleGroupFilter.group("Chest").detail(for: first), "")
        XCTAssertEqual(MuscleGroupFilter.group("Triceps").detail(for: first), "Triceps (secondary)")
        XCTAssertEqual([unassigned].muscleGroupFilters, [.all])
        XCTAssertEqual([first].muscleGroupFilters, [.all, .group("Chest"), .group("Triceps")])
    }

    func testCompletionFeedbackOnlyWhenFinalSetWasPerformed() {
        let pending = workoutSessionFixture()
        var finished = pending
        for i in finished.exercises[0].workoutSessionSets.indices {
            finished.exercises[0].workoutSessionSets[i].completionState = .completed
        }
        XCTAssertTrue(finished.completedExercise(since: pending))
        XCTAssertFalse(finished.completedExercise(since: finished))
        XCTAssertFalse(pending.completedExercise(since: finished))
        finished.exercises[0].workoutSessionSets[0].completionState = .notPerformed
        XCTAssertFalse(finished.completedExercise(since: pending))
    }

    func testExerciseRowsHideOnlyAUniformWeightUnit() {
        func exercise(_ type: LoadType) -> Exercise {
            Exercise(
                id: UUID(), name: "Row", primaryMuscleGroup: "Back",
                secondaryMuscleGroups: [], loadType: type, notes: nil, externalURL: nil,
                archivedAt: nil, createdAt: "", updatedAt: "", lockVersion: 0
            )
        }

        XCTAssertFalse([exercise(.lb), exercise(.lb)].showsLoadTypes)
        XCTAssertFalse([exercise(.kg)].showsLoadTypes)
        XCTAssertTrue([exercise(.lb), exercise(.kg)].showsLoadTypes)
        XCTAssertTrue([exercise(.lb), exercise(.bodyweight)].showsLoadTypes)
        XCTAssertTrue([exercise(.machineStack)].showsLoadTypes)
    }

    func testNewWorkoutUsesExerciseNameAndCreatesTheChosenNumberOfSets() throws {
        var movement = ExerciseFormState()
        XCTAssertFalse(movement.canSave)
        movement.name = "Goblet squat"
        movement.primaryMuscleGroup = "  "
        XCTAssertTrue(movement.canSave)
        XCTAssertEqual(movement.payload(lockVersion: nil).primaryMuscleGroup, "")
        XCTAssertEqual(LoadType.lb.detail(muscleGroup: ""), "Pounds")
        XCTAssertEqual(LoadType.lb.detail(muscleGroup: "Quads"), "Quads · Pounds")
        movement.primaryMuscleGroup = "Quads"
        XCTAssertTrue(movement.canSave)

        let exercise = Exercise(
            id: UUID(), name: movement.name, primaryMuscleGroup: movement.primaryMuscleGroup,
            secondaryMuscleGroups: [], loadType: .lb, notes: nil, externalURL: nil, archivedAt: nil,
            createdAt: "", updatedAt: "", lockVersion: 0
        )
        var form = WorkoutTemplateFormState()
        XCTAssertNotNil(form.validationMessage)
        form.name = "Leg day"
        XCTAssertNotNil(form.validationMessage)
        form.addExercise(exercise)
        form.slots[0].setCount = 3
        form.slots[0].options[0].startingLoadValue = "25"
        XCTAssertNil(form.validationMessage)
        let slot = try XCTUnwrap(form.payload(lockVersion: nil).slots.first)
        XCTAssertEqual(slot.label, exercise.name)
        XCTAssertEqual(slot.defaultExerciseID, exercise.id)
        XCTAssertEqual(slot.exerciseOptions.first?.startingLoadValue, 25)
        XCTAssertEqual(slot.setPrescriptions.map(\.position), [1, 2, 3])
        XCTAssertTrue(slot.setPrescriptions.allSatisfy { $0.repMin == 5 && $0.repMax == 8 })
    }

    func testWorkoutRejectsAnIncompleteExerciseInsteadOfSilentlyOmittingIt() {
        var form = WorkoutTemplateFormState()
        form.name = "Leg day"
        var slot = WorkoutTemplateSlotFormState(defaultExerciseID: UUID())
        slot.label = "Squat"
        form.slots = [slot, slot]
        XCTAssertNil(form.validationMessage)
        form.slots[1].label = "  "
        XCTAssertNotNil(form.validationMessage)
        form.slots[1] = slot
        form.slots[1].sets[0].repMin = "9"
        XCTAssertNotNil(form.validationMessage)
        form.slots[1] = slot
        form.slots[1].options[0].startingLoadValue = "ten"
        XCTAssertNotNil(form.validationMessage)
        form.slots[1] = slot
        form.slots[1].defaultExerciseID = nil
        XCTAssertNotNil(form.validationMessage)
    }

    @MainActor
    func testEmptyOrUnplannedWorkoutCannotStartAnUnloggableSession() async throws {
        let box = ActiveWorkoutStoreBox(state: nil)
        let model = WorkoutTemplatesViewModel(activeWorkoutStore: activeWorkoutStore(box: box))
        var template = offlineWorkoutTemplateFixture()
        XCTAssertTrue(template.canStart)
        template.slots[0].setPrescriptions = []
        let noSets = await model.startWorkout(template: template)
        XCTAssertNil(noSets)
        template.slots = []
        let empty = await model.startWorkout(template: template)
        XCTAssertNil(empty)
        XCTAssertNil(box.state)
        XCTAssertNil(model.activeSession)
    }

    @MainActor
    func testUnavailableServerIsDifferentFromAnEmptyJournalAndKeepsCachedWorkouts() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = WorkoutConfigurationStore(database: database)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        let url = URL(string: "https://fitness.example")!
        let model = WorkoutTemplatesViewModel(
            templateAPIClient: WorkoutTemplateAPIClient(baseURL: url, session: session),
            exerciseAPIClient: ExerciseAPIClient(baseURL: url, session: session),
            activeWorkoutStore: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil)),
            configurationStore: store
        )
        XCTAssertEqual(model.libraryStatus, .loading)
        defer { URLProtocolStub.requestHandler = nil }
        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        await model.load()
        XCTAssertEqual(model.libraryStatus, .offline)
        XCTAssertTrue(model.templates.isEmpty)
        let cached = offlineWorkoutTemplateFixture()
        try store.save(WorkoutConfigurationSnapshot(templates: [cached], exercises: []))
        await model.load()
        XCTAssertEqual(model.libraryStatus, .offline)
        XCTAssertEqual(model.templates, [cached])
        URLProtocolStub.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"workout_templates":[],"exercises":[]}"#.utf8))
        }
        await model.load()
        XCTAssertEqual(model.libraryStatus, .ready)
        XCTAssertTrue(model.templates.isEmpty)
    }

    func testWorkoutTemplateFormPayloadBuildsSlotPrescription() {
        let exerciseID = UUID()
        var form = WorkoutTemplateFormState()
        form.name = "Upper Body"
        form.notes = "  "
        form.focusTags = " Chest, Back, Chest "
        form.slots = [
            WorkoutTemplateSlotFormState(defaultExerciseID: exerciseID)
        ]
        form.slots[0].label = "Upper Chest Press"
        form.slots[0].restSeconds = "180"
        form.slots[0].options[0].startingLoadValue = "60"
        form.slots[0].options[0].nextLoadValue = "65"
        form.slots[0].options[0].progressionIncrement = "5"
        form.slots[0].sets[0].setType = .warmup
        form.slots[0].sets[0].repMin = "4"
        form.slots[0].sets[0].repMax = "6"
        form.slots[0].sets[0].loadStrategy = .percentageOfWorkingLoad
        form.slots[0].sets[0].loadValue = "65"

        let payload = form.payload(lockVersion: 2)

        XCTAssertEqual(payload.name, "Upper Body")
        XCTAssertNil(payload.notes)
        XCTAssertEqual(payload.focusTags, ["Chest", "Back"])
        XCTAssertEqual(payload.lockVersion, 2)
        XCTAssertEqual(payload.slots.count, 1)
        XCTAssertEqual(payload.slots[0].label, "Upper Chest Press")
        XCTAssertEqual(payload.slots[0].defaultExerciseID, exerciseID)
        XCTAssertEqual(payload.slots[0].exerciseOptions[0].startingLoadValue, 60)
        XCTAssertEqual(payload.slots[0].exerciseOptions[0].nextLoadValue, 65)
        XCTAssertEqual(payload.slots[0].exerciseOptions[0].progressionIncrement, 5)
        XCTAssertEqual(payload.slots[0].setPrescriptions[0].setType, .warmup)
        XCTAssertEqual(payload.slots[0].setPrescriptions[0].loadValue, 65)
    }

    func testWorkoutTemplateFormPayloadPreservesSubstitutesAndAdditionalPrescriptionsWhenSwitchingDefault() throws {
        let defaultExerciseID = UUID()
        let substituteExerciseID = UUID()
        let defaultOptionID = UUID()
        let substituteOptionID = UUID()
        let firstPrescriptionID = UUID()
        let secondPrescriptionID = UUID()
        let slot = WorkoutTemplateSlot(
            id: UUID(),
            position: 1,
            label: "Upper Chest Press",
            defaultExerciseID: defaultExerciseID,
            defaultExercise: templateExerciseSummary(id: defaultExerciseID, name: "Incline Dumbbell Press"),
            restSeconds: 180,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 2,
            exerciseOptions: [
                WorkoutTemplateExerciseOption(
                    id: defaultOptionID,
                    position: 1,
                    exerciseID: defaultExerciseID,
                    exercise: templateExerciseSummary(id: defaultExerciseID, name: "Incline Dumbbell Press"),
                    isDefault: true,
                    startingLoadValue: 60,
                    nextLoadValue: 65,
                    calculatedNextLoadValue: 70,
                    progressionIncrement: 5,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z"
                ),
                WorkoutTemplateExerciseOption(
                    id: substituteOptionID,
                    position: 2,
                    exerciseID: substituteExerciseID,
                    exercise: templateExerciseSummary(id: substituteExerciseID, name: "Incline Machine Press"),
                    isDefault: false,
                    startingLoadValue: 80,
                    nextLoadValue: 85,
                    calculatedNextLoadValue: 90,
                    progressionIncrement: 10,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z"
                )
            ],
            setPrescriptions: [
                WorkoutTemplateSetPrescription(
                    id: firstPrescriptionID,
                    position: 1,
                    setType: .working,
                    repMin: 5,
                    repMax: 8,
                    loadStrategy: .workingLoad,
                    loadValue: nil,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z"
                ),
                WorkoutTemplateSetPrescription(
                    id: secondPrescriptionID,
                    position: 2,
                    setType: .warmup,
                    repMin: 10,
                    repMax: 12,
                    loadStrategy: .percentageOfWorkingLoad,
                    loadValue: 50,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z"
                )
            ]
        )
        let template = WorkoutTemplate(
            id: UUID(),
            name: "Upper",
            notes: nil,
            archivedAt: nil,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 4,
            slots: [slot]
        )
        var form = WorkoutTemplateFormState(template: template)
        form.slots[0].defaultExerciseID = substituteExerciseID
        form.slots[0].sets[0].repMin = "6"

        let payload = try XCTUnwrap(form.payload(lockVersion: template.lockVersion).slots.first)

        XCTAssertEqual(form.slots[0].options[1].startingLoadValue, "80.0")
        XCTAssertEqual(form.slots[0].options[1].nextLoadValue, "85.0")
        XCTAssertEqual(form.slots[0].options[1].progressionIncrement, "10.0")
        XCTAssertEqual(payload.defaultExerciseID, substituteExerciseID)
        XCTAssertEqual(payload.exerciseOptions.map(\.id), [defaultOptionID, substituteOptionID])
        XCTAssertEqual(payload.exerciseOptions[0].startingLoadValue, 60)
        XCTAssertEqual(payload.exerciseOptions[0].nextLoadValue, 65)
        XCTAssertEqual(payload.exerciseOptions[0].progressionIncrement, 5)
        XCTAssertEqual(payload.exerciseOptions[1].exerciseID, substituteExerciseID)
        XCTAssertEqual(payload.exerciseOptions[1].startingLoadValue, 80)
        XCTAssertEqual(payload.exerciseOptions[1].nextLoadValue, 85)
        XCTAssertEqual(payload.exerciseOptions[1].progressionIncrement, 10)
        XCTAssertEqual(payload.setPrescriptions.map(\.id), [firstPrescriptionID, secondPrescriptionID])
        XCTAssertEqual(payload.setPrescriptions[0].repMin, 6)
        XCTAssertEqual(payload.setPrescriptions[1].repMin, 10)
        XCTAssertEqual(payload.setPrescriptions[1].loadValue, 50)
    }

    func testWorkoutEditorKeepsTargetsWithTheirExerciseAndValidatesEachDraft() throws {
        var plan = offlineWorkoutTemplateFixture()
        let other = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        plan.slots[0].exerciseOptions.append(other)
        var row = WorkoutTemplateSlotFormState(slot: plan.slots[0])
        let first = row.options[0]
        row.options[0].nextLoadValue = "95"
        row.options[1].startingLoadValue = "100"
        row.defaultExerciseID = other.exerciseID
        row.removeOption(other.exerciseID)
        XCTAssertEqual(row.defaultIndex, 1)
        row.removeOption(first.id)
        row.addOption(first.id)
        row.addOption(first.id)
        XCTAssertEqual(row.options.count, 2)
        XCTAssertEqual(row.options[1].optionID, first.optionID)
        XCTAssertEqual(row.options[1].nextLoadValue, "95")
        XCTAssertEqual(row.options[0].startingLoadValue, "100")
        row.options[1].progressionIncrement = "-1"
        XCTAssertNotNil(row.validationMessage)
        row.removeOption(first.id)
        XCTAssertNil(row.validationMessage)
        XCTAssertEqual(row.payload(position: 1)?.exerciseOptions.map(\.id), [other.id])
        row.setCount = 3
        row.sets[2].repMax = "1"
        XCTAssertNotNil(row.validationMessage)
        row.sets[2].repMax = "10"
        row.sets[2].loadStrategy = .explicit
        XCTAssertNotNil(row.validationMessage)
        row.sets[2].loadValue = "55"
        XCTAssertNil(row.validationMessage)
        let before = row.sets
        row.setCount = 1
        XCTAssertEqual(row.payload(position: 1)?.setPrescriptions.count, 1)
        row.setCount = 3
        XCTAssertEqual(row.sets, before)
        XCTAssertEqual(Set(row.sets.map(\.id)).count, 3)
        row.sets[2].loadStrategy = .bodyweight
        XCTAssertNil(row.payload(position: 1)?.setPrescriptions[2].loadValue)
        row.removeSet(before[1].id)
        XCTAssertEqual(row.sets.map(\.id), [before[0].id, before[2].id])
        XCTAssertEqual(row.payload(position: 1)?.setPrescriptions.map(\.position), [1, 2])
        row.removeSet(before[0].id)
        row.removeSet(before[2].id)
        XCTAssertEqual(row.setCount, 1)
    }

    @MainActor
    func testOfflinePlanReordersAndRebuildsEachSetWithoutChangingLoggedData() async throws {
        let (workout, store, library) = try editableWorkout()
        let row = try XCTUnwrap(workout.selectedExercise)
        XCTAssertTrue(workout.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 7, load: 65))
        await workout.retryPendingSync()
        let active = try XCTUnwrap(store.loadActive())
        let history = workoutSessionFixture().finishingForTest(completedAt: "2026-10-10T18:00:00.000Z")
        try store.rememberCompleted([history])
        var state = try library.snapshot()
        let original = state.templates[0]
        let alternative = routineFixture().items[0].exercise
        let second = routineFixture().items[0].exercise
        state.exercises += [alternative, second]
        var form = WorkoutTemplateFormState(template: original)
        form.addExercise(second)
        form.slots.swapAt(0, 1)
        form.slots[1].setCount = 3
        form.slots[1].sets[0].setType = .warmup
        form.slots[1].sets[0].loadStrategy = .percentageOfWorkingLoad
        form.slots[1].sets[0].loadValue = "50"
        form.slots[1].sets[1].repMin = "7"
        form.slots[1].sets[2].loadStrategy = .explicit
        form.slots[1].sets[2].loadValue = "45"
        form.slots[1].addOption(alternative.id)
        form.slots[1].options[1].startingLoadValue = "80"
        let plan = try WorkoutTemplate.local(form, original: original, exercises: state.exercises)
        state.templates = [plan]
        state.queue(.saving(plan, original: original))
        try library.commit(state)
        let offline = LibrarySync(store: library.store, uploadPlan: { _ in throw URLError(.notConnectedToInternet) })
        await offline.retry()
        let saved = try offline.snapshot().templates[0]
        XCTAssertEqual(saved.slots.map(\.position), [1, 2])
        XCTAssertEqual(saved.slots[1].id, original.slots[0].id)
        let prescriptions = saved.slots[1].setPrescriptions
        XCTAssertEqual(prescriptions.first?.id, original.slots[0].setPrescriptions.first?.id)
        XCTAssertEqual(Set(prescriptions.map(\.id)).count, 3)
        XCTAssertEqual(saved.slots[1].exerciseOptions[1].plannedSessionSets?.compactMap(\.plannedLoadValue), [40, 80, 45])
        let next = try WorkoutSessionDraft(template: saved).session
        XCTAssertEqual(next.exercises.map(\.selectedExerciseID), [second.id, row.selectedExerciseID])
        XCTAssertEqual(next.exercises[1].workoutSessionSets.map(\.targetRepMin), [5, 7, 5])
        XCTAssertEqual(next.exercises[1].workoutSessionSets.compactMap(\.plannedLoadValue), [35, 70, 45])
        var reduced = WorkoutTemplateFormState(template: saved)
        reduced.slots[1].setCount = 2
        let final = try WorkoutTemplate.local(reduced, original: saved, exercises: state.exercises)
        XCTAssertEqual(final.slots[1].setPrescriptions.map(\.id), Array(prescriptions.prefix(2)).map(\.id))
        state.templates = [final]
        state.queue(.saving(final, original: saved))
        try library.commit(state)
        var uploads = 0
        let online = LibrarySync(store: library.store, uploadPlan: { action in
            guard case .save(let edit) = action else { throw WorkoutTemplateAPIError.requestFailed }
            var result = uploads == 0 ? saved : final
            XCTAssertTrue(edit.matches(result))
            XCTAssertEqual(edit.workout_template.slots[1].setPrescriptions.map(\.id),
                           result.slots[1].setPrescriptions.map(\.id))
            uploads += 1
            result.lockVersion = uploads
            return [result]
        })
        await online.retry()
        XCTAssertEqual(uploads, 2)
        XCTAssertFalse(try online.snapshot().hasPending)
        XCTAssertEqual(try store.loadActive(), active)
        XCTAssertEqual(try store.cachedSessions(), [history])
    }

    @MainActor
    func testRemovingAnAlternativeWaitsForAnEarlierOfflineSwapAndResults() async throws {
        var original = offlineWorkoutTemplateFixture()
        let option = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        original.slots[0].exerciseOptions.append(option)
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let draft = try WorkoutSessionDraft(template: original)
        try store.save(.init(session: draft.session, workoutTemplate: original,
                             pendingSessionCreation: .init(payload: draft.payload)))
        var form = WorkoutTemplateFormState(template: original)
        form.slots[0].removeOption(option.exerciseID)
        let edited = try WorkoutTemplate.local(form, original: original, exercises: [])
        var state = WorkoutConfigurationSnapshot(templates: [edited], exercises: [])
        state.queue(.saving(edited, original: original))
        var calls: [String] = []
        let library = LibrarySync(store: .init(database: database), uploadPlan: { _ in
            calls.append("remove")
            return [edited]
        })
        try library.commit(state)
        await library.retry()
        XCTAssertTrue(calls.isEmpty)
        let model = ActiveWorkoutViewModel(session: draft.session, store: store, library: library,
            createWorkoutSession: { _ in throw URLError(.notConnectedToInternet) })
        XCTAssertTrue(model.queueSwap(to: option.exercise, option: option))
        let swapped = try XCTUnwrap(model.selectedExercise)
        XCTAssertTrue(model.record(set: swapped.workoutSessionSets[0], exerciseID: swapped.id, reps: 6, load: 105))
        let finished = await model.finishWorkout()
        XCTAssertTrue(finished)
        let queued = try XCTUnwrap(store.pendingWorkouts().first)
        await library.retry()
        XCTAssertTrue(calls.isEmpty)
        let reopened = ActiveWorkoutViewModel(session: queued.session, store: store, library: library,
            createWorkoutSession: { payload in
                calls.append("start")
                XCTAssertEqual(payload, draft.payload)
                return draft.session
            }, updateWorkoutSession: { _, _ in
                calls.append("finish")
                return queued.session
            }, updateWorkoutSessionExercise: { _, payload in
                calls.append("swap")
                XCTAssertEqual(payload.workoutTemplateExerciseOptionID, option.id)
                return swapped
            }, updateWorkoutSessionSet: { _, payload in
                calls.append("set")
                XCTAssertEqual(payload.actualLoadValue, 105)
                XCTAssertEqual(payload.actualReps, 6)
                return queued.session.exercises[0].workoutSessionSets[0]
            })
        await reopened.retryPendingSync()
        await library.retry()
        XCTAssertEqual(calls, ["start", "swap", "set", "finish", "remove"])
        XCTAssertFalse(try library.snapshot().hasPending)
        XCTAssertEqual(store.recentWorkouts().sessions.first?.exercises.first?.selectedExerciseID, option.exerciseID)
    }

    func testWorkoutSessionAPIClientListsCompletedSessionsWithRailsEnvelope() async throws {
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        var completedSession = workoutSessionFixture()
        completedSession.status = .completed
        completedSession.completedAt = "2026-10-03T12:30:00.000Z"

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let responseData = try JSONSerialization.data(withJSONObject: [
                "workout_sessions": try JSONSerialization.jsonObject(
                    with: JSONEncoder().encode([completedSession])
                ),
                "meta": ["limit": 25, "offset": 50, "total": 76]
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let page = try await apiClient.listWorkoutSessions(limit: 25, offset: 50)

        let request = try XCTUnwrap(requestBox.request)
        let queryItems = try XCTUnwrap(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        )

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_sessions")
        XCTAssertEqual(
            queryItems,
            [
                URLQueryItem(name: "status", value: "completed"),
                URLQueryItem(name: "limit", value: "25"),
                URLQueryItem(name: "offset", value: "50")
            ]
        )
        XCTAssertEqual(page.sessions, [completedSession])
        XCTAssertEqual(page.limit, 25)
        XCTAssertEqual(page.offset, 50)
        XCTAssertEqual(page.total, 76)
        XCTAssertTrue(page.hasNextPage)
    }

    func testWorkoutSessionAPIClientCreatesClientSnapshotWithRailsEnvelope() async throws {
        let draft = try WorkoutSessionDraft(
            template: offlineWorkoutTemplateFixture(),
            startedAt: Date(timeIntervalSince1970: 0)
        )
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (
                response,
                try JSONEncoder().encode(["workout_session": draft.session])
            )
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let session = try await apiClient.createWorkoutSession(payload: draft.payload)

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let payload = try XCTUnwrap(body["workout_session"] as? [String: Any])
        let exercise = try XCTUnwrap((payload["exercises"] as? [[String: Any]])?.first)
        let set = try XCTUnwrap((exercise["workout_session_sets"] as? [[String: Any]])?.first)

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_sessions")
        XCTAssertEqual(payload["id"] as? String, draft.session.id.uuidString)
        XCTAssertEqual(exercise["id"] as? String, draft.session.exercises[0].id.uuidString)
        XCTAssertEqual(set["id"] as? String, draft.session.exercises[0].workoutSessionSets[0].id.uuidString)
        XCTAssertEqual(set["planned_load_value"] as? Double, 70)
        XCTAssertEqual(session, draft.session)
    }

    func testWorkoutSessionDraftClonesCachedRailsPlan() throws {
        let template = offlineWorkoutTemplateFixture()
        let identifiers = [UUID(), UUID(), UUID()]
        var remainingIdentifiers = identifiers

        let draft = try WorkoutSessionDraft(
            template: template,
            startedAt: Date(timeIntervalSince1970: 0),
            makeID: { remainingIdentifiers.removeFirst() }
        )

        XCTAssertEqual(draft.session.id, identifiers[0])
        XCTAssertEqual(draft.session.startedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(draft.session.workoutTemplateName, template.name)
        XCTAssertEqual(draft.session.exercises[0].id, identifiers[1])
        XCTAssertEqual(draft.session.exercises[0].plannedWorkingLoadValue, 70)
        XCTAssertEqual(draft.session.exercises[0].workoutSessionSets[0].id, identifiers[2])
        XCTAssertEqual(draft.session.exercises[0].workoutSessionSets[0].plannedLoadValue, 70)
        XCTAssertEqual(draft.payload.id, draft.session.id)
        XCTAssertEqual(draft.payload.exercises[0].workoutSessionSets[0].plannedLoadValue, 70)
    }

    func testSQLiteStoresActiveWorkoutConfigurationAndPendingRoutineStart() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let activeWorkoutStore = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let configurationStore = WorkoutConfigurationStore(database: database)
        let routineSessionStartStore = RoutineSessionStartStore(database: database)
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        let activeState = ActiveWorkoutState(
            session: draft.session,
            workoutTemplate: template,
            pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload)
        )
        let configuration = WorkoutConfigurationSnapshot(templates: [template], exercises: [])
        let pendingRoutineStart = RoutineSessionStartPayload(
            id: UUID(),
            routineID: UUID(),
            startedAt: "2026-10-10T18:00:00.000Z",
            items: []
        )

        try activeWorkoutStore.save(activeState)
        try configurationStore.save(configuration)
        try routineSessionStartStore.save(pendingRoutineStart)

        XCTAssertEqual(try activeWorkoutStore.loadActive(), activeState)
        XCTAssertEqual(try configurationStore.load(), configuration)
        XCTAssertEqual(try routineSessionStartStore.load(), pendingRoutineStart)

        try activeWorkoutStore.remove(activeState.session.id)
        try routineSessionStartStore.clear()

        XCTAssertNil(try activeWorkoutStore.loadActive())
        XCTAssertEqual(try configurationStore.load(), configuration)
        XCTAssertNil(try routineSessionStartStore.load())
    }

    @MainActor
    func testOfflineWorkoutsSurviveReopeningAndOnlyOneActiveSessionBlocksStart() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let template = offlineWorkoutTemplateFixture()
        let first = try await logOfflineWorkout(template, store: store, day: 0, reps: 8)
        let second = try await logOfflineWorkout(template, store: store, day: 14, reps: 6)
        let canceled = try await logOfflineWorkout(template, store: store, day: 20, reps: 5, cancel: true)

        let reopened = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        XCTAssertNil(try reopened.loadActive())
        let templates = WorkoutTemplatesViewModel(activeWorkoutStore: reopened)
        let started = await templates.startWorkout(template: template)
        let active = try XCTUnwrap(started)
        let duplicate = await templates.startWorkout(template: template)
        XCTAssertNil(duplicate)
        XCTAssertEqual(try reopened.loadActive()?.session, active)
        let queued = try reopened.pendingWorkouts()
        XCTAssertEqual(queued.map(\.session.id), [first.id, second.id, canceled.id])
        XCTAssertEqual(queued.map(\.session.status), [.completed, .completed, .canceled])
        XCTAssertEqual(queued.map(\.pendingSessionCreation?.id), [first.id, second.id, canceled.id])
        XCTAssertEqual(queued.map(\.pendingSessionUpdate?.payload.status), [.completed, .completed, .canceled])
        XCTAssertEqual(queued.map { $0.pendingSetUpdates.first?.payload.actualReps }, [8, 6, 5])
        XCTAssertTrue(queued.allSatisfy { $0.workoutTemplate == template })
        XCTAssertEqual(active.exercises.first?.workoutSessionSets.first?.plannedLoadValue, 70)

        let history = WorkoutHistoryViewModel(
            activeWorkoutStore: reopened,
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { _ in throw URLError(.notConnectedToInternet) }
        )
        await history.load()
        XCTAssertEqual(history.entries.map(\.session), [second, first])
        XCTAssertEqual(history.entries.map(\.syncState), [.pending, .pending])
        XCTAssertEqual(history.cancellationSyncState, .pending)
    }

    @MainActor
    func testFinishedWorkoutsRetryInOrderAndKeepOnlyUnresolvedChanges() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let template = offlineWorkoutTemplateFixture()
        let first = try await logOfflineWorkout(template, store: store, day: 0, reps: 8)
        let second = try await logOfflineWorkout(template, store: store, day: 1, reps: 7)
        let canceled = try await logOfflineWorkout(template, store: store, day: 2, reps: 5, cancel: true)
        let templates = WorkoutTemplatesViewModel(activeWorkoutStore: store)
        _ = await templates.startWorkout(template: template)
        let active = try XCTUnwrap(store.loadActive())
        var created: [UUID] = []
        var logged: [UUID] = []
        var finished: [UUID] = []
        var rejectCompletion = true

        func retry() async throws {
            try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store) { session, store in
                ActiveWorkoutViewModel(
                    session: session,
                    store: store,
                    createWorkoutSession: { payload in
                        XCTAssertEqual(payload.id, session.id)
                        created.append(payload.id)
                        return session
                    },
                    updateWorkoutSession: { id, payload in
                        XCTAssertEqual(id, session.id)
                        XCTAssertEqual(payload.status, session.status)
                        XCTAssertNil(try store.loadByID(id)?.pendingSessionCreation)
                        XCTAssertEqual(try store.loadByID(id)?.pendingSetUpdates, [])
                        finished.append(id)
                        if id == second.id && rejectCompletion {
                            throw WorkoutSessionAPIError.requestFailed(statusCode: 503)
                        }
                        return session
                    },
                    updateWorkoutSessionSet: { id, payload in
                        let set = session.exercises[0].workoutSessionSets[0]
                        XCTAssertEqual(id, set.id)
                        XCTAssertEqual(payload.actualReps, set.actualReps)
                        XCTAssertNil(try store.loadByID(session.id)?.pendingSessionCreation)
                        logged.append(id)
                        if session.id == first.id {
                            throw WorkoutSessionAPIError.requestFailed(statusCode: 422)
                        }
                        return set
                    }
                )
            }
        }

        try await retry()
        XCTAssertEqual(created, [first.id, second.id, canceled.id])
        XCTAssertEqual(logged, [first, second, canceled].map { $0.exercises[0].workoutSessionSets[0].id })
        XCTAssertEqual(finished, [second.id, canceled.id])
        XCTAssertEqual(try store.loadByID(first.id)?.syncIssues.first?.statusCode, 422)
        XCTAssertNotNil(try store.loadByID(second.id)?.pendingSessionUpdate)
        XCTAssertNil(try store.loadByID(canceled.id))

        rejectCompletion = false
        try await retry()
        XCTAssertEqual(created.count, 3)
        XCTAssertEqual(logged.count, 3)
        XCTAssertEqual(finished, [second.id, canceled.id, second.id])
        XCTAssertEqual(try store.pendingWorkouts().map(\.session.id), [first.id])
        XCTAssertEqual(try store.loadActive(), active)
    }

    @MainActor
    func testDelayedCompletionCannotClearNewWorkoutOrReplayInFlightFinish() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let template = offlineWorkoutTemplateFixture()
        let original = workoutSessionFixture()
        let templates = WorkoutTemplatesViewModel(activeWorkoutStore: store)
        let workout = ActiveWorkoutViewModel(
            session: original,
            store: store,
            updateWorkoutSession: { id, payload in
                let started = await templates.startWorkout(template: template)
                XCTAssertNotNil(started)
                try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store) { session, store in
                    ActiveWorkoutViewModel(session: session, store: store, updateWorkoutSession: { _, _ in
                        XCTFail("The original finish request is still in flight.")
                        throw URLError(.cancelled)
                    })
                }
                return original.finishingForTest(completedAt: try XCTUnwrap(payload.completedAt))
            }
        )

        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        XCTAssertNil(try store.loadByID(original.id))
        XCTAssertEqual(try store.loadActive()?.session, templates.activeSession)
        XCTAssertNotNil(try store.loadActive()?.pendingSessionCreation)
    }

    @MainActor
    func testLostCancellationReplyReconcilesOnlyMatchingServerState() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let original = workoutSessionFixture()
        let workout = ActiveWorkoutViewModel(
            session: original,
            store: store,
            updateWorkoutSession: { _, _ in throw URLError(.timedOut) }
        )
        let canceled = await workout.cancelWorkout()
        XCTAssertTrue(canceled)

        let history = WorkoutHistoryViewModel(
            activeWorkoutStore: store,
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { _ in WorkoutSessionPage(sessions: [], limit: 50, offset: 0, total: 0) }
        )
        for serverCopy in [original, workout.session] {
            try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store) { session, store in
                ActiveWorkoutViewModel(
                    session: session,
                    store: store,
                    getWorkoutSession: { _ in serverCopy },
                    updateWorkoutSession: { _, _ in throw WorkoutSessionAPIError.requestFailed(statusCode: 422) }
                )
            }
            await history.load()
            XCTAssertTrue(history.entries.isEmpty)
            if serverCopy.status == .active {
                XCTAssertEqual(history.cancellationSyncState, .needsAttention)
                XCTAssertNotNil(try store.loadByID(original.id)?.pendingSessionUpdate)
            }
        }
        XCTAssertNil(try store.loadByID(original.id))
        XCTAssertNil(history.cancellationSyncState)
    }

    @MainActor
    func testOlderViewCannotOverwriteWorkoutFinishedWhileSetRequestWasInFlight() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let session = workoutSessionFixture()
        var acknowledgedLocally = false
        let workout = ActiveWorkoutViewModel(
            session: session,
            store: store,
            updateWorkoutSessionSet: { _, _ in
                XCTAssertTrue(acknowledgedLocally)
                let reopened = ActiveWorkoutViewModel(session: session, store: store)
                let finished = await reopened.finishWorkout()
                XCTAssertTrue(finished)
                return reopened.session.exercises[0].workoutSessionSets[0]
            }
        )

        let exercise = session.exercises[0]
        XCTAssertTrue(workout.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: 7, load: 65))
        acknowledgedLocally = true
        XCTAssertEqual(try store.loadActive()?.pendingSetUpdates.first?.payload.actualReps, 7)
        await workout.retryPendingSync()
        XCTAssertNil(try store.loadActive())
        let queued = try XCTUnwrap(store.loadByID(session.id))
        XCTAssertEqual(queued.session.status, .completed)
        XCTAssertEqual(queued.pendingSessionUpdate?.payload.status, .completed)
        XCTAssertEqual(queued.pendingSetUpdates.first?.payload.actualReps, 7)
    }

    @MainActor
    func testHistoryPrefersAllUnsentCopiesAcrossPagesAndShowsConflicts() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let template = offlineWorkoutTemplateFixture()
        let first = try await logOfflineWorkout(template, store: store, day: 0, reps: 8)
        let second = try await logOfflineWorkout(template, store: store, day: 1, reps: 6)
        var staleFirst = first
        var staleSecond = second
        staleFirst.workoutTemplateName = "Stale"
        staleSecond.workoutTemplateName = "Stale"
        let history = WorkoutHistoryViewModel(
            activeWorkoutStore: store,
            retryFinishedWorkouts: { store in
                try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store) { session, store in
                    ActiveWorkoutViewModel(session: session, store: store, createWorkoutSession: { _ in
                        if session.id == first.id {
                            throw WorkoutSessionAPIError.requestFailed(statusCode: 422)
                        }
                        throw URLError(.notConnectedToInternet)
                    })
                }
            },
            listWorkoutSessions: { offset in
                WorkoutSessionPage(sessions: [offset == 0 ? staleSecond : staleFirst], limit: 1, offset: offset, total: 2)
            }
        )
        await history.load()
        XCTAssertTrue(history.canLoadMore)
        await history.loadMore()
        XCTAssertEqual(history.entries.map(\.session), [second, first])
        XCTAssertEqual(history.entries.map(\.syncState), [.pending, .needsAttention])
        XCTAssertFalse(history.canLoadMore)
    }

    func testLegacyActiveAndFinishedWorkoutDocumentsRetainUnsentChanges() throws {
        for isFinished in [false, true] {
            let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
            let draft = try WorkoutSessionDraft(template: offlineWorkoutTemplateFixture())
            let completedAt = "2026-10-10T18:00:00.000Z"
            let state = ActiveWorkoutState(
                session: isFinished ? draft.session.finishingForTest(completedAt: completedAt) : draft.session,
                pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload),
                pendingSessionUpdate: isFinished ? PendingWorkoutSessionUpdate(
                    sessionID: draft.session.id,
                    payload: WorkoutSessionStatusPayload(status: .completed, completedAt: completedAt, lockVersion: 0)
                ) : nil
            )
            try database.save(JSONEncoder().encode(state), forKey: "active_workout")
            let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
            XCTAssertEqual(try store.loadActive(), isFinished ? nil : state)
            XCTAssertEqual(try store.pendingWorkouts(), isFinished ? [state] : [])
            XCTAssertEqual(try store.loadByID(draft.session.id), state)
            XCTAssertNil(try database.data(forKey: "active_workout"))
        }
    }

    func testLegacyUpgradeNeverOverwritesAnotherCopyOfTheSameWorkout() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let session = workoutSessionFixture()
        let legacyData = try JSONEncoder().encode(ActiveWorkoutState(session: session))
        let other = ActiveWorkoutState(session: session.finishingForTest(completedAt: "2026-10-10T18:00:00.000Z"))
        try store.save(other)
        try database.save(legacyData, forKey: "active_workout")
        XCTAssertThrowsError(try store.loadActive())
        XCTAssertEqual(try database.data(forKey: "active_workout"), legacyData)
        let data = try XCTUnwrap(database.data(forKey: "workout_session.\(session.id.uuidString)"))
        XCTAssertEqual(try JSONDecoder().decode(ActiveWorkoutState.self, from: data), other)
    }

    @MainActor
    func testPlanConflictStopsReplayWithoutDroppingEdits() async throws {
        let store = WorkoutConfigurationStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true))
        let plan = offlineWorkoutTemplateFixture()
        var state = WorkoutConfigurationSnapshot(templates: [plan], exercises: [])
        let change = PlanChange(action: .save(.init(plan: plan, original: plan)))
        state.queue(change)
        try store.save(state)
        var attempts = 0
        let library = LibrarySync(store: store, uploadPlan: { _ in
            attempts += 1
            throw WorkoutTemplateAPIError.rejected(statusCode: 409)
        })
        await library.retry()
        await library.retry()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try store.load()?.planConflict, change.id)
        XCTAssertEqual(try store.load()?.templates, [plan])
        XCTAssertEqual(try store.load()?.planChanges, [change])
    }

    @MainActor
    func testPlanSavedAndUsedBeforeReconnectionRetainsIDsAndTargets() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = WorkoutConfigurationStore(database: database)
        let row = Exercise(id: UUID(), name: "Row", primaryMuscleGroup: "Back", secondaryMuscleGroups: [],
                           loadType: .lb, createdAt: "", updatedAt: "", lockVersion: 0)
        try store.save(.init(templates: [], exercises: [row]))
        var form = WorkoutTemplateFormState()
        form.name = "Upper"
        form.addExercise(row)
        form.slots[0].setCount = 3
        form.slots[0].options[0].startingLoadValue = "75"
        let plan = try WorkoutTemplate.local(form, original: nil, exercises: [row])
        var state = WorkoutConfigurationSnapshot(templates: [plan], exercises: [row])
        state.queue(.init(action: .save(.init(plan: plan, original: nil))))
        try store.save(state)
        let offline = LibrarySync(store: store, uploadPlan: { _ in throw URLError(.notConnectedToInternet) })
        await offline.retry()
        let reopened = try XCTUnwrap(store.load()?.templates.first)
        let draft = try WorkoutSessionDraft(template: reopened)
        let sets = try XCTUnwrap(draft.session.exercises.first?.workoutSessionSets)
        XCTAssertEqual(sets.compactMap(\.workoutTemplateSetPrescriptionID), plan.slots[0].setPrescriptions.map(\.id))
        XCTAssertEqual(sets.compactMap(\.plannedLoadValue), [75,75,75])
        var edit = WorkoutTemplateFormState(template: reopened)
        edit.name = "Pull day"
        let renamed = try WorkoutTemplate.local(edit, original: reopened, exercises: [row])
        state.templates = [renamed]
        state.queue(.init(action: .save(.init(plan: renamed, original: reopened))))
        try store.save(state)
        var versions: [Int?] = []
        let online = LibrarySync(store: store, uploadPlan: { action in
            guard case .save(let change) = action else { return [] }
            versions.append(change.workout_template.lockVersion)
            XCTAssertEqual(change.client_id, plan.id)
            var uploaded = versions.count == 1 ? plan : renamed
            uploaded.lockVersion = versions.count
            return [uploaded]
        })
        await online.retry()
        XCTAssertEqual(versions, [nil, 1])
        XCTAssertEqual(try store.load()?.templates.first?.name, "Pull day")
        XCTAssertEqual(try store.load()?.planChanges?.count, 0)
    }

    @MainActor
    func testWorkoutTemplatesLoadRefreshesCachedConfiguration() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let configurationStore = WorkoutConfigurationStore(database: database)
        var cachedTemplate = offlineWorkoutTemplateFixture()
        cachedTemplate.name = "Cached Lower"
        var serverTemplate = cachedTemplate
        serverTemplate.name = "Updated Lower"
        try configurationStore.save(
            WorkoutConfigurationSnapshot(templates: [cachedTemplate], exercises: [])
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        let baseURL = URL(string: "https://fitness.example")!
        let viewModel = WorkoutTemplatesViewModel(
            templateAPIClient: WorkoutTemplateAPIClient(baseURL: baseURL, session: urlSession),
            exerciseAPIClient: ExerciseAPIClient(baseURL: baseURL, session: urlSession),
            activeWorkoutStore: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil)),
            configurationStore: configurationStore
        )

        URLProtocolStub.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let data: Data
            if request.url?.path == "/api/v1/workout_templates" {
                data = try JSONEncoder().encode(["workout_templates": [serverTemplate]])
            } else {
                data = try JSONEncoder().encode(["exercises": [Exercise]()])
            }
            return (response, data)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        await viewModel.load()

        XCTAssertEqual(viewModel.templates.map(\.name), ["Updated Lower"])
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(try configurationStore.load()?.templates.map(\.name), ["Updated Lower"])
    }

    @MainActor
    func testWorkoutOrderPersistsOfflineAndQueuesFailedReorder() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = WorkoutConfigurationStore(database: database)
        let upper = offlineWorkoutTemplateFixture()
        let core = WorkoutTemplate(id: UUID(), name: "Core", createdAt: upper.createdAt,
                                   updatedAt: upper.updatedAt, lockVersion: 3, slots: [])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        let session = URLSession(configuration: config)
        let url = URL(string: "https://fitness.example")!
        let model = WorkoutTemplatesViewModel(
            templateAPIClient: WorkoutTemplateAPIClient(baseURL: url, session: session),
            exerciseAPIClient: ExerciseAPIClient(baseURL: url, session: session),
            activeWorkoutStore: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil)),
            configurationStore: store
        )
        defer { URLProtocolStub.requestHandler = nil }
        URLProtocolStub.requestHandler = { @Sendable request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.path, "/api/v1/workout_templates/reorder")
            let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
            let entries = try XCTUnwrap(json["workout_templates"])
            XCTAssertEqual(entries.compactMap { $0["id"] as? String }, [upper, core].map { $0.id.uuidString.lowercased() })
            XCTAssertEqual(entries.last?["lock_version"] as? Int, 3)
            XCTAssertNil(entries.first?["slots"])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONEncoder().encode(["workout_templates": [upper, core]]))
        }
        try store.save(.init(templates: [core, upper], exercises: []))
        try await model.saveOrder([upper, core])
        await model.sync.retry()
        XCTAssertEqual(try store.load()?.templates, [upper, core])
        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        try await model.saveOrder([core, upper])
        await model.load()
        XCTAssertEqual(model.templates, [core, upper])
        XCTAssertEqual(try store.load()?.planChanges?.count, 1)
        XCTAssertEqual(model.libraryStatus, .offline)
    }

    func testWorkoutSessionAPIClientUpdatesSessionSetWithRailsEnvelope() async throws {
        let setID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: urlSession
        )
        let payload = WorkoutSessionSetUpdatePayload(
            actualReps: 4,
            actualLoadValue: 65,
            completionState: .attemptedButTargetNotMet,
            completedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 2
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            var set = self.workoutSessionSetFixture(id: setID, position: 1)
            set.actualReps = payload.actualReps
            set.actualLoadValue = payload.actualLoadValue
            set.completionState = payload.completionState
            set.completedAt = payload.completedAt
            set.lockVersion = payload.lockVersion + 1
            let responseData = try JSONEncoder().encode([
                "workout_session_set": set
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let set = try await apiClient.updateWorkoutSessionSet(id: setID, payload: payload)

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let bodyPayload = try XCTUnwrap(body["workout_session_set"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_session_sets/\(setID.uuidString)")
        XCTAssertEqual(bodyPayload["actual_reps"] as? Int, 4)
        XCTAssertEqual(bodyPayload["actual_load_value"] as? Double, 65)
        XCTAssertEqual(bodyPayload["completion_state"] as? String, "attempted_but_target_not_met")
        XCTAssertEqual(bodyPayload["completed_at"] as? String, "2026-10-03T12:00:00.000Z")
        XCTAssertEqual(bodyPayload["lock_version"] as? Int, 2)
        XCTAssertEqual(set.lockVersion, 3)
    }

    func testWorkoutSessionAPIClientSubstitutesSessionExerciseWithRailsEnvelope() async throws {
        let sessionExerciseID = UUID()
        let optionID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let payload = WorkoutSessionExerciseUpdatePayload(
            workoutTemplateExerciseOptionID: optionID,
            lockVersion: 2,
            selectedExerciseLoadType: .machineStack
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            var exercise = self.workoutSessionFixture().exercises[0]
            exercise.workoutTemplateExerciseOptionID = optionID
            exercise.selectedExerciseID = UUID()
            exercise.selectedExercise.name = "Incline Smith Press"
            exercise.plannedWorkingLoadValue = 80
            exercise.lockVersion = payload.lockVersion + 1
            let responseData = try JSONEncoder().encode([
                "workout_session_exercise": exercise
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let exercise = try await apiClient.updateWorkoutSessionExercise(
            id: sessionExerciseID,
            payload: payload
        )

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let bodyPayload = try XCTUnwrap(body["workout_session_exercise"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_session_exercises/\(sessionExerciseID.uuidString)")
        XCTAssertEqual(bodyPayload["workout_template_exercise_option_id"] as? String, optionID.uuidString)
        XCTAssertEqual(bodyPayload["selected_exercise_load_type"] as? String, "machine_stack")
        XCTAssertEqual(bodyPayload["lock_version"] as? Int, 2)
        XCTAssertEqual(exercise.selectedExercise.name, "Incline Smith Press")
        XCTAssertEqual(exercise.plannedWorkingLoadValue, 80)
        XCTAssertEqual(exercise.lockVersion, 3)
    }

    func testWorkoutTemplateAPIClientCreatesNestedExerciseOption() async throws {
        let slotID = UUID()
        let exerciseID = UUID()
        let option = workoutTemplateExerciseOptionFixture(
            exerciseID: exerciseID,
            name: "Incline Machine Press"
        )
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutTemplateAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let exercisePayload = ExercisePayload(
            name: "Incline Machine Press",
            primaryMuscleGroup: "Chest",
            secondaryMuscleGroups: ["Shoulders"],
            loadType: .machineStack,
            notes: nil,
            externalURL: nil,
            lockVersion: nil
        )
        let payload = WorkoutTemplateExerciseOptionCreatePayload(
            workoutTemplateSlotID: slotID,
            exerciseID: exerciseID,
            exercise: exercisePayload,
            startingLoadValue: 80,
            progressionIncrement: 10
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let responseData = try JSONEncoder().encode([
                "workout_template_exercise_option": option
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let createdOption = try await apiClient.createExerciseOption(payload)

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let bodyPayload = try XCTUnwrap(body["workout_template_exercise_option"] as? [String: Any])
        let nestedExercise = try XCTUnwrap(bodyPayload["exercise"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_template_exercise_options")
        XCTAssertEqual(bodyPayload["workout_template_slot_id"] as? String, slotID.uuidString)
        XCTAssertEqual(bodyPayload["exercise_id"] as? String, exerciseID.uuidString)
        XCTAssertEqual(nestedExercise["name"] as? String, "Incline Machine Press")
        XCTAssertEqual(nestedExercise["load_type"] as? String, "machine_stack")
        XCTAssertEqual(bodyPayload["starting_load_value"] as? Double, 80)
        XCTAssertEqual(bodyPayload["progression_increment"] as? Double, 10)
        XCTAssertEqual(createdOption, option)
    }

    func testWorkoutTemplateAPIClientLoadsWorkoutSuggestion() async throws {
        let templateID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutTemplateAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration),
            sessionCookie: "fitness_test_token"
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let responseData = try JSONSerialization.data(withJSONObject: [
                "workout_suggestion": [
                    "workout_template_id": templateID.uuidString,
                    "workout_template_name": "Upper Body",
                    "focus_tags": ["Upper Body"],
                    "last_relevant_at": "2026-10-08T12:00:00.000Z"
                ]
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let fetchedSuggestion = try await apiClient.getWorkoutSuggestion()
        let suggestion = try XCTUnwrap(fetchedSuggestion)
        let request = try XCTUnwrap(requestBox.request)

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_suggestion")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "fitness_session=fitness_test_token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(suggestion.workoutTemplateID, templateID)
        XCTAssertEqual(suggestion.workoutTemplateName, "Upper Body")
        XCTAssertEqual(suggestion.focusTags, ["Upper Body"])
        XCTAssertEqual(suggestion.lastRelevantAt, "2026-10-08T12:00:00.000Z")
    }

    func testWorkoutTemplateAPIClientReturnsNoSuggestionForNoContent() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = WorkoutTemplateAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )

        URLProtocolStub.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 204,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let suggestion = try await apiClient.getWorkoutSuggestion()

        XCTAssertNil(suggestion)
    }

    func testWorkoutSessionAPIClientFinishesSessionWithRailsEnvelope() async throws {
        let sessionID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: urlSession
        )
        let payload = WorkoutSessionStatusPayload(
            status: .completed,
            completedAt: "2026-10-03T12:20:00.000Z",
            lockVersion: 2
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            var session = self.workoutSessionFixture()
            session.status = .completed
            session.completedAt = payload.completedAt
            session.lockVersion = payload.lockVersion + 1
            let responseData = try JSONEncoder().encode([
                "workout_session": session
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let session = try await apiClient.updateWorkoutSession(id: sessionID, payload: payload)

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let bodyPayload = try XCTUnwrap(body["workout_session"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_sessions/\(sessionID.uuidString)")
        XCTAssertEqual(bodyPayload["status"] as? String, "completed")
        XCTAssertEqual(bodyPayload["completed_at"] as? String, "2026-10-03T12:20:00.000Z")
        XCTAssertEqual(bodyPayload["lock_version"] as? Int, 2)
        XCTAssertEqual(session.status, .completed)
        XCTAssertEqual(session.lockVersion, 3)
    }

    func testWorkoutSessionAPIClientCancelsSessionWithRailsEnvelope() async throws {
        let sessionID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: urlSession
        )
        let payload = WorkoutSessionStatusPayload(
            status: .canceled,
            completedAt: nil,
            canceledAt: "2026-10-03T12:20:00.000Z",
            lockVersion: 2
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            var session = self.workoutSessionFixture()
            session.status = .canceled
            session.canceledAt = payload.canceledAt
            session.lockVersion = payload.lockVersion + 1
            let responseData = try JSONEncoder().encode([
                "workout_session": session
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let session = try await apiClient.updateWorkoutSession(id: sessionID, payload: payload)

        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let bodyPayload = try XCTUnwrap(body["workout_session"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/workout_sessions/\(sessionID.uuidString)")
        XCTAssertEqual(bodyPayload["status"] as? String, "canceled")
        XCTAssertEqual(bodyPayload["canceled_at"] as? String, "2026-10-03T12:20:00.000Z")
        XCTAssertNil(bodyPayload["completed_at"])
        XCTAssertEqual(bodyPayload["lock_version"] as? Int, 2)
        XCTAssertEqual(session.status, .canceled)
        XCTAssertEqual(session.lockVersion, 3)
    }

    func testActiveWorkoutStateDecodesLegacyPendingSessionCompletion() throws {
        let session = workoutSessionFixture()
        let completedAt = "2026-10-03T12:20:00.000Z"
        let pendingUpdate = PendingWorkoutSessionUpdate(
            sessionID: session.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: completedAt,
                lockVersion: session.lockVersion
            )
        )
        let sessionData = try JSONEncoder().encode(session)
        let pendingUpdateData = try JSONEncoder().encode(pendingUpdate)
        var sessionObject = try XCTUnwrap(JSONSerialization.jsonObject(with: sessionData) as? [String: Any])
        var exercises = try XCTUnwrap(sessionObject["exercises"] as? [[String: Any]])
        exercises[0].removeValue(forKey: "lock_version")
        sessionObject["exercises"] = exercises
        let stateData = try JSONSerialization.data(withJSONObject: [
            "session": sessionObject,
            "pending_set_updates": [],
            "pending_session_completion": try XCTUnwrap(
                JSONSerialization.jsonObject(with: pendingUpdateData) as? [String: Any]
            ),
            "sync_issues": []
        ])

        let state = try JSONDecoder().decode(ActiveWorkoutState.self, from: stateData)

        XCTAssertEqual(state.pendingSessionUpdate, pendingUpdate)
        XCTAssertEqual(state.session.exercises[0].lockVersion, 0)
    }

    func testWorkoutSessionAPIClientIncludesResponseStatusForFailures() async throws {
        let setID = UUID()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        let apiClient = WorkoutSessionAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: urlSession
        )
        let payload = WorkoutSessionSetUpdatePayload(
            actualReps: 4,
            actualLoadValue: 65,
            completionState: .attemptedButTargetNotMet,
            completedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 2
        )

        URLProtocolStub.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 409,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!

            return (response, Data())
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        do {
            _ = try await apiClient.updateWorkoutSessionSet(id: setID, payload: payload)
            XCTFail("Expected request to fail.")
        } catch let error as WorkoutSessionAPIError {
            XCTAssertEqual(error, .requestFailed(statusCode: 409))
        }
    }

    @MainActor
    func testWorkoutHistoryCombinesPendingLocalCompletionWithServerHistory() async {
        var pendingSession = workoutSessionFixture()
        pendingSession.status = .completed
        pendingSession.completedAt = "2026-10-03T12:30:00.000Z"
        pendingSession.exercises[0].workoutSessionSets[0].actualReps = 8
        pendingSession.exercises[0].workoutSessionSets[0].actualLoadValue = 65
        pendingSession.exercises[0].workoutSessionSets[0].completionState = .completed
        let pendingUpdate = PendingWorkoutSessionUpdate(
            sessionID: pendingSession.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: pendingSession.completedAt,
                lockVersion: pendingSession.lockVersion
            )
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: pendingSession,
                pendingSessionUpdate: pendingUpdate
            )
        )
        var staleServerCopy = pendingSession
        staleServerCopy.exercises[0].workoutSessionSets[0].actualReps = nil
        staleServerCopy.exercises[0].workoutSessionSets[0].actualLoadValue = nil
        staleServerCopy.exercises[0].workoutSessionSets[0].completionState = .pending
        var olderServerSession = workoutSessionFixture()
        olderServerSession.status = .completed
        olderServerSession.startedAt = "2026-10-02T12:00:00.000Z"
        olderServerSession.completedAt = "2026-10-02T12:30:00.000Z"
        let viewModel = WorkoutHistoryViewModel(
            activeWorkoutStore: activeWorkoutStore(box: box),
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { _ in
                WorkoutSessionPage(
                    sessions: [staleServerCopy, olderServerSession],
                    limit: 50,
                    offset: 0,
                    total: 2
                )
            }
        )

        await viewModel.load()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.entries.count, 2)
        XCTAssertEqual(viewModel.entries[0].id, pendingSession.id)
        XCTAssertEqual(viewModel.entries[0].syncState, .pending)
        XCTAssertEqual(
            viewModel.entries[0].session.exercises[0].workoutSessionSets[0].actualReps,
            8
        )
        XCTAssertEqual(viewModel.entries[1].id, olderServerSession.id)
        XCTAssertNil(viewModel.entries[1].syncState)
    }

    @MainActor
    func testWorkoutHistoryKeepsLocalCompletionWhenRefreshFails() async {
        var pendingSession = workoutSessionFixture()
        pendingSession.status = .completed
        pendingSession.completedAt = "2026-10-03T12:30:00.000Z"
        let failedSet = pendingSession.exercises[0].workoutSessionSets[0]
        let payload = WorkoutSessionSetUpdatePayload(
            actualReps: 4,
            actualLoadValue: 65,
            completionState: .attemptedButTargetNotMet,
            completedAt: pendingSession.completedAt,
            lockVersion: failedSet.lockVersion
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: pendingSession,
                syncIssues: [
                    WorkoutSessionSetSyncIssue(
                        setID: failedSet.id,
                        payload: payload,
                        statusCode: 409
                    )
                ]
            )
        )
        let viewModel = WorkoutHistoryViewModel(
            activeWorkoutStore: activeWorkoutStore(box: box),
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { _ in throw URLError(.notConnectedToInternet) }
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.entries.count, 1)
        XCTAssertEqual(viewModel.entries[0].session, pendingSession)
        XCTAssertEqual(viewModel.entries[0].syncState, .needsAttention)
        XCTAssertTrue(viewModel.isOffline)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testOfflineHistoryShowsSavedResultsAndReturnsToServerPagination() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        var saved = workoutSessionFixture()
        saved.status = .completed
        try store.rememberCompleted([saved])
        var offline = true
        let viewModel = WorkoutHistoryViewModel(activeWorkoutStore: store, listWorkoutSessions: { _ in
            if offline { throw URLError(.cannotConnectToHost) }
            return WorkoutSessionPage(sessions: [saved], limit: 1, offset: 0, total: 2)
        })

        await viewModel.load()
        XCTAssertTrue(viewModel.isOffline)
        XCTAssertEqual(viewModel.entries.map(\.id), [saved.id])
        XCTAssertFalse(viewModel.canLoadMore)
        offline = false
        await viewModel.load()
        XCTAssertFalse(viewModel.isOffline)
        XCTAssertEqual(viewModel.entries.map(\.id), [saved.id])
        XCTAssertTrue(viewModel.canLoadMore)
    }

    @MainActor
    func testHistoryServerFailureIsDistinctFromOffline() async throws {
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let viewModel = WorkoutHistoryViewModel(activeWorkoutStore: store, listWorkoutSessions: { _ in
            throw WorkoutSessionAPIError.requestFailed(statusCode: 500)
        })
        await viewModel.load()
        XCTAssertFalse(viewModel.isOffline)
        XCTAssertEqual(viewModel.errorMessage, "Could not refresh workout history.")
    }

    @MainActor
    func testWorkoutHistoryLoadsSubsequentPages() async {
        var newerSession = workoutSessionFixture()
        newerSession.status = .completed
        newerSession.startedAt = "2026-10-03T12:00:00.000Z"
        var olderSession = workoutSessionFixture(id: UUID())
        olderSession.status = .completed
        olderSession.startedAt = "2026-10-02T12:00:00.000Z"
        var requestedOffsets: [Int] = []
        let viewModel = WorkoutHistoryViewModel(
            activeWorkoutStore: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil)),
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { offset in
                requestedOffsets.append(offset)
                if offset == 0 {
                    return WorkoutSessionPage(
                        sessions: [newerSession],
                        limit: 1,
                        offset: 0,
                        total: 2
                    )
                }

                return WorkoutSessionPage(
                    sessions: [olderSession],
                    limit: 1,
                    offset: 1,
                    total: 2
                )
            }
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.entries.map(\.id), [newerSession.id])
        XCTAssertTrue(viewModel.canLoadMore)

        await viewModel.loadMore()

        XCTAssertEqual(requestedOffsets, [0, 1])
        XCTAssertEqual(viewModel.entries.map(\.id), [newerSession.id, olderSession.id])
        XCTAssertFalse(viewModel.canLoadMore)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testWorkoutHistoryKeepsLoadedPageWhenLocalStoreFails() async {
        var newerSession = workoutSessionFixture()
        newerSession.status = .completed
        newerSession.startedAt = "2026-10-03T12:00:00.000Z"
        var olderSession = workoutSessionFixture(id: UUID())
        olderSession.status = .completed
        olderSession.startedAt = "2026-10-02T12:00:00.000Z"
        let failingStore = ActiveWorkoutStore(
            loadAll: { throw ActiveWorkoutStoreFailure.failed },
            save: { _ in },
            remove: { _ in }
        )
        let viewModel = WorkoutHistoryViewModel(
            activeWorkoutStore: failingStore,
            retryFinishedWorkouts: { _ in },
            listWorkoutSessions: { offset in
                WorkoutSessionPage(
                    sessions: offset == 0 ? [newerSession] : [olderSession],
                    limit: 1,
                    offset: offset,
                    total: 2
                )
            }
        )

        await viewModel.load()
        await viewModel.loadMore()

        XCTAssertEqual(viewModel.entries.map(\.id), [newerSession.id, olderSession.id])
        XCTAssertFalse(viewModel.canLoadMore)
        XCTAssertEqual(viewModel.errorMessage, "Could not load workouts awaiting sync.")
    }

    @MainActor
    func testThirdSetCorrectionDuringUploadKeepsLatestValueAndRestOnCompletion() async throws {
        var session = workoutSessionFixture()
        let third = workoutSessionSetFixture(position: 3)
        session.exercises[0].workoutSessionSets.append(third)
        let exercise = session.exercises[0]
        let box = ActiveWorkoutStoreBox(state: nil)
        let store = activeWorkoutStore(box: box)
        var correct: (() -> Void)?
        var requests: [WorkoutSessionSetUpdatePayload] = []
        let workout = ActiveWorkoutViewModel(
            session: session, store: store,
            updateWorkoutSessionSet: { id, payload in
                var result = try XCTUnwrap(exercise.workoutSessionSets.first { $0.id == id })
                if id == third.id {
                    requests.append(payload)
                    if requests.count == 1 { correct?() }
                }
                result.actualReps = payload.actualReps
                result.actualLoadValue = payload.actualLoadValue
                result.completedAt = payload.completedAt
                result.completionState = payload.completionState
                result.lockVersion = payload.lockVersion + 1
                return result
            }
        )
        for set in exercise.workoutSessionSets {
            XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 6, load: 65))
        }
        XCTAssertTrue(workout.isSessionComplete)
        let opened = workout.session.exercises[0].workoutSessionSets[2]
        let rest = workout.restEndsAt
        correct = { [unowned workout] in
            XCTAssertTrue(workout.record(set: opened, exerciseID: exercise.id, reps: 8, load: 70))
            XCTAssertEqual(box.state?.pendingSetUpdates.last?.payload.actualReps, 8)
        }
        await workout.retryPendingSync()
        XCTAssertEqual(requests.compactMap(\.actualReps), [6, 8])
        XCTAssertEqual(requests.map(\.lockVersion), [0, 1])
        XCTAssertEqual(requests.last?.completedAt, opened.completedAt)
        XCTAssertEqual(workout.restEndsAt, rest)
        XCTAssertTrue(workout.isSessionComplete)
        XCTAssertEqual(workout.pendingSyncCount, 0)
        let saved = try XCTUnwrap(store.loadActive()).session.exercises[0].workoutSessionSets[2]
        XCTAssertEqual(saved.actualReps, 8)
        XCTAssertEqual(saved.actualLoadValue, 70)
        XCTAssertEqual(saved.lockVersion, 2)
        XCTAssertFalse(workout.record(set: opened, exerciseID: exercise.id, reps: 5, load: 65))
    }

    @MainActor
    func testRepSheetStaysValidWhenOnlyServerMetadataChanges() async throws {
        let session = workoutSessionFixture()
        let exercise = session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let box = ActiveWorkoutStoreBox(state: nil)
        let workout = ActiveWorkoutViewModel(
            session: session, store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, payload in
                var result = set
                result.actualReps = payload.actualReps
                result.actualLoadValue = payload.actualLoadValue
                result.completedAt = payload.completedAt
                result.completionState = payload.completionState
                result.updatedAt = "2026-10-03T12:10:00.000Z"
                result.lockVersion = 1
                return result
            }
        )
        XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 7, load: 65))
        let opened = workout.session.exercises[0].workoutSessionSets[0]
        await workout.retryPendingSync()
        XCTAssertTrue(workout.record(set: opened, exerciseID: exercise.id, reps: 8, load: 65))
        XCTAssertEqual(box.state?.pendingSetUpdates.first?.payload.lockVersion, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates.first?.payload.actualReps, 8)
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].updatedAt, "2026-10-03T12:10:00.000Z")
    }

    @MainActor
    func testCorrectionSurvivesLostReplyAndRelaunchWithoutReplacingSomeoneElsesEdit() async throws {
        for serverHasOurValue in [true, false] {
            let session = workoutSessionFixture()
            let exercise = session.exercises[0]
            let set = exercise.workoutSessionSets[0]
            let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
            var correct: (() -> Void)?
            let workout = ActiveWorkoutViewModel(
                session: session, store: store,
                updateWorkoutSessionSet: { _, _ in
                    correct?()
                    throw URLError(.networkConnectionLost)
                }
            )
            XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 7, load: 65))
            var remote = workout.session
            remote.exercises[0].workoutSessionSets[0].lockVersion = 1
            if !serverHasOurValue { remote.exercises[0].workoutSessionSets[0].actualReps = 5 }
            let opened = workout.session.exercises[0].workoutSessionSets[0]
            correct = { [unowned workout] in
                XCTAssertTrue(workout.record(set: opened, exerciseID: exercise.id, reps: 8, load: 65))
            }
            await workout.retryPendingSync()

            var versions: [Int] = []
            let reopened = ActiveWorkoutViewModel(
                session: session, store: store, getWorkoutSession: { _ in remote },
                updateWorkoutSessionSet: { _, payload in
                    versions.append(payload.lockVersion)
                    XCTAssertEqual(payload.actualReps, 8)
                    guard payload.lockVersion == 1 else { throw WorkoutSessionAPIError.requestFailed(statusCode: 409) }
                    var saved = opened
                    saved.actualReps = payload.actualReps
                    saved.lockVersion = 2
                    return saved
                }
            )
            await reopened.retryPendingSync()
            XCTAssertEqual(versions, serverHasOurValue ? [0, 1] : [0])
            XCTAssertEqual(reopened.syncIssueCount, serverHasOurValue ? 0 : 1)
            XCTAssertEqual(try store.loadActive()?.session.exercises[0].workoutSessionSets[0].actualReps, 8)
        }
    }

    @MainActor
    func testRejectedUploadDoesNotConsumeAQueuedCorrection() async throws {
        let session = workoutSessionFixture()
        let exercise = session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let box = ActiveWorkoutStoreBox(state: nil)
        var correct: (() -> Void)?
        var attempts: [Int?] = []
        let workout = ActiveWorkoutViewModel(
            session: session, store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, payload in
                attempts.append(payload.actualReps)
                if attempts.count == 1 {
                    correct?()
                    throw WorkoutSessionAPIError.requestFailed(statusCode: 422)
                }
                throw URLError(.notConnectedToInternet)
            }
        )
        XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 7, load: 65))
        let opened = workout.session.exercises[0].workoutSessionSets[0]
        correct = { [unowned workout] in
            XCTAssertTrue(workout.record(set: opened, exerciseID: exercise.id, reps: 6, load: 65))
        }
        await workout.retryPendingSync()
        XCTAssertEqual(attempts, [7, 6])
        XCTAssertEqual(box.state?.pendingSetUpdates.first?.payload.actualReps, 6)
        XCTAssertEqual(workout.syncIssueCount, 0)
    }

    @MainActor
    func testRotationAdvancesOfflineAcrossRepeatsButIgnoresOtherWorkoutsAndRetries() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let upper = UUID(), core = UUID(), lowerA = UUID(), lowerB = UUID()
        let order = [upper, core, lowerA, upper, lowerB]
        let rotation = WorkoutRotation(templateIDs: order)
        XCTAssertEqual(WorkoutRotation(templateIDs: order, after: core).next?.templateID, lowerA)
        XCTAssertEqual(WorkoutRotation(templateIDs: order, after: lowerB).next?.templateID, upper)
        try database.save(JSONEncoder().encode(rotation), forKey: WorkoutRotation.key)
        for (index, id) in ([lowerB] + order).enumerated() {
            let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
            let session = workoutSessionFixture(templateID: id)
            let workout = ActiveWorkoutViewModel(
                session: session, store: store,
                updateWorkoutSession: { _, _ in throw URLError(.notConnectedToInternet) },
                updateWorkoutSessionSet: { _, _ in throw URLError(.notConnectedToInternet) }
            )
            let finished = await workout.finishWorkout()
            XCTAssertTrue(finished)
            let queued = try XCTUnwrap(store.loadByID(session.id))
            try store.save(queued)
            XCTAssertEqual(try store.pendingWorkouts().count, index + 1)
            let saved = try XCTUnwrap(WorkoutRotation.load(from: database))
            XCTAssertEqual(saved.nextID, rotation.steps[index % order.count].id)
        }
    }

    func testAdjacentRepeatsRequireDistinctCompletedSessions() {
        let id = UUID()
        var rotation = WorkoutRotation(templateIDs: [id, id, UUID()])
        var session = workoutSessionFixture(templateID: id)
        XCTAssertFalse(rotation.advance(after: session))
        session.status = .completed
        XCTAssertTrue(rotation.advance(after: session))
        XCTAssertFalse(rotation.advance(after: session))
        XCTAssertEqual(rotation.nextID, rotation.steps[1].id)
    }

    @MainActor
    func testRecordedRowsSurviveOfflineRelaunchCorrectionAndFinish() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let session = workoutSessionFixture()
        let exercise = session.exercises[0]
        let second = exercise.workoutSessionSets[1]
        let workout = ActiveWorkoutViewModel(session: session, store: store)
        XCTAssertTrue(workout.record(set: second, exerciseID: exercise.id, reps: 4, load: second.plannedLoadValue))
        XCTAssertNotNil(workout.restEndsAt)
        XCTAssertEqual(workout.selectedExercise?.workoutSessionSets[0], exercise.workoutSessionSets[0])
        XCTAssertFalse(workout.record(set: second, exerciseID: exercise.id, reps: 8, load: 80))

        let reopened = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let resumed = ActiveWorkoutViewModel(
            session: session, store: reopened,
            updateWorkoutSessionSet: { _, _ in throw URLError(.notConnectedToInternet) }
        )
        let saved = resumed.session.exercises[0].workoutSessionSets[1]
        XCTAssertEqual(saved.actualReps, 4)
        XCTAssertEqual(saved.actualLoadValue, 65)
        XCTAssertEqual(saved.completionState, .attemptedButTargetNotMet)
        XCTAssertTrue(resumed.record(set: saved, exerciseID: exercise.id, reps: 6, load: 62.5))
        XCTAssertEqual(resumed.restEndsAt, workout.restEndsAt)
        let queue = try XCTUnwrap(reopened.loadActive()).pendingSetUpdates
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.first?.payload.completedAt, saved.completedAt)
        XCTAssertEqual(queue.first?.payload.actualLoadValue, 62.5)
        XCTAssertEqual(queue.first?.payload.actualReps, 6)
        let finished = await resumed.finishWorkout()
        XCTAssertTrue(finished)
        XCTAssertNil(try reopened.loadActive())
        XCTAssertEqual(try reopened.pendingWorkouts().count, 1)

        var next = workoutSessionFixture()
        next.startedAt = "2026-10-06T12:00:00.000Z"
        next.exercises = [exercise]
        var staleCopy = resumed.session
        staleCopy.exercises[0].workoutSessionSets[1].actualReps = 4
        try reopened.rememberCompleted([staleCopy])
        let offline = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        XCTAssertEqual(offline.recentWorkouts().sessions.count, 1)
        let last = try XCTUnwrap(offline.recentWorkouts().performances(for: exercise, before: next).first)
        XCTAssertNil(last.result(for: exercise.workoutSessionSets[0], in: exercise))
        XCTAssertEqual(last.result(for: second, in: exercise)?.actualReps, 6)
        XCTAssertEqual(last.result(for: second, in: exercise)?.actualLoadValue, 62.5)
    }

    @MainActor
    func testRecentWorkoutLimitDoesNotTrimFinishedWorkoutsAwaitingSync() throws {
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        var sessions = [WorkoutSession]()
        for index in 0..<52 {
            var session = workoutSessionFixture()
            session.status = .completed
            session.startedAt = Date(timeIntervalSince1970: Double(index * 60)).apiTimestamp
            sessions.append(session)
            let completion = WorkoutSessionStatusPayload(
                status: .completed, completedAt: session.startedAt, canceledAt: nil, lockVersion: 0
            )
            try store.save(ActiveWorkoutState(
                session: session,
                pendingSessionUpdate: PendingWorkoutSessionUpdate(sessionID: session.id, payload: completion)
            ))
        }
        try store.rememberCompleted(sessions)
        XCTAssertEqual(try store.cachedSessions().count, 50)
        XCTAssertEqual(store.recentWorkouts().sessions.map(\.id), sessions.reversed().prefix(50).map(\.id))
        XCTAssertEqual(try store.pendingWorkouts().count, 52)
    }

    @MainActor
    func testPreviousResultsRemainAfterSuccessfulSyncAndCacheRefresh() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        var session = workoutSessionFixture()
        session.startedAt = "2026-10-01T12:00:00.000Z"
        session.exercises[0].workoutSessionSets[0].actualReps = 8
        session.exercises[0].workoutSessionSets[0].actualLoadValue = 60
        session.exercises[0].workoutSessionSets[0].completionState = .completed
        let workout = ActiveWorkoutViewModel(
            session: session, store: store,
            updateWorkoutSession: { _, payload in
                var result = session
                result.status = payload.status
                result.completedAt = payload.completedAt
                return result
            }
        )
        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        XCTAssertTrue(try store.pendingWorkouts().isEmpty)
        let reopened = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let exercise = session.exercises[0]
        let next = workoutSessionFixture()
        let history = reopened.recentWorkouts()
        let last = try XCTUnwrap(history.performances(for: exercise, before: next).first)
        XCTAssertEqual(last.result(for: exercise.workoutSessionSets[0], in: exercise)?.actualLoadValue, 60)
        try reopened.rememberCompleted([workout.session, workout.session])
        XCTAssertEqual(reopened.recentWorkouts().sessions.count, 1)
    }

    func testLastTimeIgnoresUnrelatedFutureCanceledAndSkippedWorkouts() throws {
        let current = workoutSessionFixture()
        let exercise = current.exercises[0]
        func previous() -> WorkoutSession {
            var session = workoutSessionFixture()
            session.status = .completed
            session.startedAt = "2026-10-01T12:00:00.000Z"
            session.exercises = [exercise]
            session.exercises[0].workoutSessionSets[0].completionState = .attemptedButTargetNotMet
            session.exercises[0].workoutSessionSets[0].actualReps = 3
            return session
        }
        var canceled = previous()
        canceled.status = .canceled
        var future = previous()
        future.startedAt = "2026-12-01T12:00:00.000Z"
        var swapped = previous()
        swapped.exercises[0].selectedExerciseID = UUID()
        var otherUnits = previous()
        otherUnits.exercises[0].selectedExercise.loadType = .kg
        var skipped = previous()
        skipped.exercises[0].workoutSessionSets[0].completionState = .notPerformed
        let recent = RecentWorkouts(sessions: [current, canceled, future, swapped, otherUnits, skipped, previous()])
        let matches = recent.performances(for: exercise, before: current)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.result(for: exercise.workoutSessionSets[0], in: exercise)?.actualReps, 3)
    }

    func testLastTimeKeepsWorkingSetsAlignedWhenWarmupsOrPrescriptionsChange() {
        var current = workoutSessionFixture().exercises[0]
        var previous = current
        previous.workoutSessionSets[0].actualReps = 8
        previous.workoutSessionSets[0].completionState = .completed
        previous.workoutSessionSets[1].completionState = .notPerformed
        var warmup = workoutSessionSetFixture(position: 0)
        warmup.setType = .warmup
        current.workoutSessionSets.insert(warmup, at: 0)
        let last = RecentWorkouts.Performance(date: "2026-10-01", exercise: previous)
        XCTAssertNil(last.result(for: warmup, in: current))
        XCTAssertEqual(last.result(for: current.workoutSessionSets[1], in: current)?.actualReps, 8)
        XCTAssertNil(last.result(for: current.workoutSessionSets[2], in: current))

        let stableID = UUID()
        previous.workoutSessionSets[0].workoutTemplateSetPrescriptionID = stableID
        current.workoutSessionSets[2].workoutTemplateSetPrescriptionID = stableID
        let shifted = RecentWorkouts.Performance(date: "2026-10-01", exercise: previous)
        XCTAssertNil(shifted.result(for: current.workoutSessionSets[1], in: current))
        XCTAssertEqual(shifted.result(for: current.workoutSessionSets[2], in: current)?.actualReps, 8)
    }

    @MainActor
    func testActiveWorkoutSaveSetDefaultsLoadPersistsLocallyAndMergesServerSet() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let store = activeWorkoutStore(box: box)
        let session = workoutSessionFixture()
        let currentSet = session.exercises[0].workoutSessionSets[0]
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: store,
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSessionSet: { id, payload in
                XCTAssertEqual(id, currentSet.id)
                XCTAssertEqual(payload.lockVersion, currentSet.lockVersion)

                var syncedSet = currentSet
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion = currentSet.lockVersion + 1
                return syncedSet
            }
        )

        let exercise = viewModel.session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let didSave = viewModel.record(set: set, exerciseID: exercise.id, reps: 7, load: set.plannedLoadValue)
        if didSave { await viewModel.retryPendingSync() }

        XCTAssertTrue(didSave)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .completed)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].actualReps, 7)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].actualLoadValue, 65)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].lockVersion, 1)
        XCTAssertEqual(viewModel.selectedExercise?.workoutSessionSets[1].completionState, .pending)
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].actualReps, 7)
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].lockVersion, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
    }

    @MainActor
    func testActiveWorkoutSaveSetMarksBelowTargetAsAttemptedButTargetNotMet() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let exercise = viewModel.session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let didSave = viewModel.record(set: set, exerciseID: exercise.id, reps: 4, load: set.plannedLoadValue)
        if didSave { await viewModel.retryPendingSync() }

        XCTAssertTrue(didSave)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .attemptedButTargetNotMet)
    }

    @MainActor
    func testActiveWorkoutSaveSetRejectsInvalidLoad() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in
                XCTFail("Server sync should not run when load validation fails.")
                throw ActiveWorkoutStoreFailure.failed
            }
        )

        let exercise = viewModel.session.exercises[0]
        for load in [-1, .nan, .infinity, 100_000_000] {
            XCTAssertFalse(viewModel.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: 7, load: load))
        }
        XCTAssertEqual(viewModel.errorMessage, "Enter a valid load.")
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .pending)
        XCTAssertNil(box.state)
    }

    @MainActor
    func testActiveWorkoutSaveSetKeepsPendingSyncWhenServerUpdateFails() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let exercise = viewModel.session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let didSave = viewModel.record(set: set, exerciseID: exercise.id, reps: 7, load: set.plannedLoadValue)
        if didSave { await viewModel.retryPendingSync() }

        XCTAssertTrue(didSave)
        XCTAssertNil(viewModel.errorMessage) // Offline saves use the pending indicator.
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates.count, 1)
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].actualReps, 7)
    }

    @MainActor
    func testActiveWorkoutRetriesPendingSetUpdatesFromLocalState() async throws {
        let session = workoutSessionFixture()
        let currentSet = session.exercises[0].workoutSessionSets[0]
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: currentSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: currentSet.lockVersion
            )
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                pendingSetUpdates: [pendingUpdate]
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { id, payload in
                XCTAssertEqual(id, pendingUpdate.setID)
                XCTAssertEqual(payload, pendingUpdate.payload)

                var syncedSet = currentSet
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion = currentSet.lockVersion + 1
                return syncedSet
            }
        )

        XCTAssertEqual(viewModel.pendingSyncCount, 1)

        await viewModel.retryPendingSetUpdates()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].lockVersion, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].lockVersion, 1)
    }

    @MainActor
    func testActiveWorkoutRetryRefreshesStalePendingSetUpdate() async {
        let session = workoutSessionFixture()
        let firstSet = session.exercises[0].workoutSessionSets[0]
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: firstSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: firstSet.lockVersion
            )
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                pendingSetUpdates: [pendingUpdate]
            )
        )
        var updateAttempts = 0
        var refreshedSession = session
        refreshedSession.exercises[0].workoutSessionSets[0].lockVersion = 4
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            getWorkoutSession: { id in
                XCTAssertEqual(id, session.id)
                return refreshedSession
            },
            updateWorkoutSessionSet: { id, payload in
                XCTAssertEqual(id, pendingUpdate.setID)
                updateAttempts += 1

                if updateAttempts == 1 {
                    XCTAssertEqual(payload.lockVersion, firstSet.lockVersion)
                    throw WorkoutSessionAPIError.requestFailed(statusCode: 409)
                }

                XCTAssertEqual(payload.lockVersion, 4)

                var syncedSet = firstSet
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion = payload.lockVersion + 1
                return syncedSet
            }
        )

        await viewModel.retryPendingSetUpdates()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(updateAttempts, 2)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.syncIssueCount, 0)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].lockVersion, 5)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.syncIssues, [])
    }

    @MainActor
    func testActiveWorkoutRetryKeepsStaleConflictAsSyncIssueWhenServerSetHasDifferentActuals() async {
        let session = workoutSessionFixture()
        let firstSet = session.exercises[0].workoutSessionSets[0]
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: firstSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: firstSet.lockVersion
            )
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                pendingSetUpdates: [pendingUpdate]
            )
        )
        var updateAttempts = 0
        var refreshedSession = session
        refreshedSession.exercises[0].workoutSessionSets[0].actualReps = 5
        refreshedSession.exercises[0].workoutSessionSets[0].actualLoadValue = 60
        refreshedSession.exercises[0].workoutSessionSets[0].completionState = .attemptedButTargetNotMet
        refreshedSession.exercises[0].workoutSessionSets[0].completedAt = "2026-10-03T12:01:00.000Z"
        refreshedSession.exercises[0].workoutSessionSets[0].lockVersion = 4
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            getWorkoutSession: { id in
                XCTAssertEqual(id, session.id)
                return refreshedSession
            },
            updateWorkoutSessionSet: { _, _ in
                updateAttempts += 1

                if updateAttempts > 1 {
                    XCTFail("Conflicting server actuals should not be overwritten with a refreshed lock_version.")
                }

                throw WorkoutSessionAPIError.requestFailed(statusCode: 409)
            }
        )

        await viewModel.retryPendingSetUpdates()

        XCTAssertEqual(updateAttempts, 1)
        XCTAssertEqual(viewModel.errorMessage, "Some set syncs need attention.")
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.syncIssueCount, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.syncIssues.count, 1)
        XCTAssertEqual(box.state?.syncIssues.first?.setID, pendingUpdate.setID)
        XCTAssertEqual(box.state?.syncIssues.first?.payload, pendingUpdate.payload)
        XCTAssertEqual(box.state?.syncIssues.first?.statusCode, 409)
    }

    @MainActor
    func testActiveWorkoutRetryMovesValidationFailureToSyncIssueAndContinuesQueue() async {
        let session = workoutSessionFixture()
        let firstSet = session.exercises[0].workoutSessionSets[0]
        let secondSet = session.exercises[0].workoutSessionSets[1]
        let firstPendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: firstSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: firstSet.lockVersion
            )
        )
        let secondPendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: secondSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 8,
                actualLoadValue: 70,
                completionState: .completed,
                completedAt: "2026-10-03T12:05:00.000Z",
                lockVersion: secondSet.lockVersion
            )
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                pendingSetUpdates: [firstPendingUpdate, secondPendingUpdate]
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { id, payload in
                if id == firstPendingUpdate.setID {
                    throw WorkoutSessionAPIError.requestFailed(statusCode: 422)
                }

                XCTAssertEqual(id, secondPendingUpdate.setID)
                XCTAssertEqual(payload, secondPendingUpdate.payload)

                var syncedSet = secondSet
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion = payload.lockVersion + 1
                return syncedSet
            }
        )

        await viewModel.retryPendingSetUpdates()

        XCTAssertEqual(viewModel.errorMessage, "Some set syncs need attention.")
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.syncIssueCount, 1)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[1].lockVersion, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.syncIssues.count, 1)
        XCTAssertEqual(box.state?.syncIssues.first?.setID, firstPendingUpdate.setID)
        XCTAssertEqual(box.state?.syncIssues.first?.statusCode, 422)
    }

    @MainActor
    func testActiveWorkoutSaveSetDoesNotMutateSessionWhenLocalPersistenceFails() async {
        let store = ActiveWorkoutStore(
            loadAll: { [] },
            save: { _ in throw ActiveWorkoutStoreFailure.failed },
            remove: { _ in }
        )
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: store,
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSessionSet: { _, _ in
                XCTFail("Server sync should not run when local persistence fails.")
                throw ActiveWorkoutStoreFailure.failed
            }
        )

        let exercise = viewModel.session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let didSave = viewModel.record(set: set, exerciseID: exercise.id, reps: 7, load: set.plannedLoadValue)
        if didSave { await viewModel.retryPendingSync() }

        XCTAssertFalse(didSave)
        XCTAssertEqual(viewModel.errorMessage, "Could not save set.")
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .pending)
        XCTAssertNil(viewModel.session.exercises[0].workoutSessionSets[0].actualReps)
    }

    @MainActor
    func testZeroRepAttemptSurvivesReopenAndCanBeCleared() throws {
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let session = workoutSessionFixture()
        let model = ActiveWorkoutViewModel(session: session, store: store)
        let row = session.exercises[0]
        XCTAssertTrue(model.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 0, load: 65))
        let saved = try XCTUnwrap(store.loadActive())
        let set = saved.session.exercises[0].workoutSessionSets[0]
        XCTAssertEqual(set.actualReps, 0)
        XCTAssertEqual(set.actualLoadValue, 65)
        XCTAssertEqual(set.completionState, .attemptedButTargetNotMet)
        XCTAssertNotNil(model.restEndsAt)
        let resumed = ActiveWorkoutViewModel(session: saved.session, store: store)
        XCTAssertTrue(resumed.clearSet(set, exerciseID: row.id))
        XCTAssertNil(resumed.session.exercises[0].workoutSessionSets[0].actualReps)
    }

    @MainActor
    func testActiveWorkoutSaveSetRejectsNegativeReps() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in
                XCTFail("Server sync should not run when validation fails.")
                throw ActiveWorkoutStoreFailure.failed
            }
        )

        let exercise = viewModel.session.exercises[0]
        let didSave = viewModel.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: -1, load: 65)

        XCTAssertFalse(didSave)
        XCTAssertEqual(viewModel.errorMessage, "Enter reps before saving.")
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .pending)
    }

    @MainActor
    func testActiveWorkoutChangesOnlyTheTappedWeightAndDismissesRest() {
        let viewModel = ActiveWorkoutViewModel(
            session: workoutSessionFixture(),
            store: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil)),
            now: { Date(timeIntervalSince1970: 1_000) },
            updateWorkoutSessionSet: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let exercise = viewModel.session.exercises[0]
        XCTAssertTrue(viewModel.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: 8, load: 70))
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].actualLoadValue, 70)
        XCTAssertEqual(viewModel.restEndsAt, Date(timeIntervalSince1970: 1_180))
        XCTAssertEqual(viewModel.selectedExercise?.workoutSessionSets[1], exercise.workoutSessionSets[1])
        viewModel.dismissRest()
        XCTAssertNil(viewModel.restEndsAt)
    }

    @MainActor
    func testClearingThirdSetReopensExerciseOfflineAndPreservesPlanAndEarlierSets() async throws {
        var session = workoutSessionFixture()
        session.exercises[0].workoutSessionSets.append(workoutSessionSetFixture(position: 3))
        session.exercises[0].workoutTemplateSlotID = UUID()
        var other = workoutSessionFixture().exercises[0]
        other.position = 2
        session.exercises.append(other)
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let exercise = session.exercises[0]
        let workout = ActiveWorkoutViewModel(session: session, store: store)
        for set in exercise.workoutSessionSets {
            XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: set.position == 3 ? 4 : 7, load: 80))
        }
        XCTAssertEqual(workout.session.trainingOrder.first?.id, other.id)
        let logged = workout.session.exercises[0].workoutSessionSets
        XCTAssertEqual(logged[2].completionState, .attemptedButTargetNotMet)
        XCTAssertNotNil(workout.restEndsAt)
        XCTAssertTrue(workout.clearSet(logged[2], exerciseID: exercise.id))
        XCTAssertNil(workout.restEndsAt)
        XCTAssertEqual(workout.session.trainingOrder.first?.id, exercise.id)
        XCTAssertEqual(workout.selectedExercise?.workoutSessionSets[2], exercise.workoutSessionSets[2])
        XCTAssertFalse(workout.canModifySelectedExercise)
        XCTAssertFalse(workout.clearSet(logged[2], exerciseID: exercise.id))

        let reopened = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let state = try XCTUnwrap(reopened.loadActive())
        XCTAssertEqual(state.session.exercises[0].workoutSessionSets.prefix(2), logged.prefix(2))
        XCTAssertEqual(state.session.exercises[1], other)
        XCTAssertEqual(state.pendingSetUpdates.count, 3)
        let clear = try XCTUnwrap(state.pendingSetUpdates.last?.payload)
        XCTAssertEqual(clear.completionState, .pending)
        XCTAssertNil(clear.actualReps)
        XCTAssertNil(clear.actualLoadValue)
        XCTAssertNil(clear.completedAt)
        let resumed = ActiveWorkoutViewModel(
            session: session, store: reopened, updateWorkoutSessionSet: { _, _ in throw URLError(.notConnectedToInternet) }
        )
        let skipped = await resumed.skipSelectedExercise()
        XCTAssertTrue(skipped)
        XCTAssertEqual(resumed.session.exercises[0].workoutSessionSets.map(\.actualReps), [7, 7, nil])
        XCTAssertEqual(resumed.session.trainingOrder.first?.id, other.id)
        XCTAssertEqual(try reopened.loadActive()?.pendingSetUpdates.last?.payload.completionState, .notPerformed)
    }

    @MainActor
    func testClearDuringLastUploadSendsPendingAndAllowsReentry() async throws {
        let draft = try WorkoutSessionDraft(template: offlineWorkoutTemplateFixture())
        let exercise = draft.session.exercises[0]
        let set = exercise.workoutSessionSets[0]
        let box = ActiveWorkoutStoreBox(state: nil)
        var clear: (() -> Void)?
        var sent: [WorkoutSessionSetCompletionState] = []
        let workout = ActiveWorkoutViewModel(
            session: draft.session, store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, payload in
                XCTAssertEqual(payload.lockVersion, sent.count)
                sent.append(payload.completionState)
                if sent.count == 1 { clear?() }
                var remote = set
                remote.actualReps = payload.actualReps
                remote.actualLoadValue = payload.actualLoadValue
                remote.completionState = payload.completionState
                remote.completedAt = payload.completedAt
                remote.lockVersion = sent.count
                return remote
            }
        )
        XCTAssertFalse(workout.clearSet(set, exerciseID: exercise.id))
        XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 7, load: 80))
        XCTAssertTrue(workout.isSessionComplete)
        let recorded = workout.session.exercises[0].workoutSessionSets[0]
        clear = { [unowned workout] in
            XCTAssertTrue(workout.clearSet(recorded, exerciseID: exercise.id))
        }
        await workout.retryPendingSync()
        XCTAssertEqual(sent, [.completed, .pending])
        XCTAssertFalse(workout.isSessionComplete)
        XCTAssertTrue(workout.canModifySelectedExercise)
        XCTAssertEqual(workout.pendingSyncCount, 0)
        let reopened = try XCTUnwrap(workout.selectedExercise?.workoutSessionSets.first)
        XCTAssertEqual(reopened.completionState, .pending)
        XCTAssertNil(reopened.actualReps)
        XCTAssertEqual(reopened.plannedLoadValue, 70)
        XCTAssertTrue(workout.record(set: reopened, exerciseID: exercise.id, reps: 6, load: 70))
        XCTAssertFalse(workout.clearSet(recorded, exerciseID: exercise.id))
        await workout.retryPendingSync()
        XCTAssertEqual(sent, [.completed, .pending, .completed])
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].actualReps, 6)
    }

    @MainActor
    func testClearKeepsUnrelatedRestAndFinishingEarlyDoesNotResurrectSet() async throws {
        let session = workoutSessionFixture()
        let exercise = session.exercises[0]
        let box = ActiveWorkoutStoreBox(state: nil)
        let workout = ActiveWorkoutViewModel(
            session: session, store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in throw URLError(.notConnectedToInternet) }
        )
        for set in exercise.workoutSessionSets {
            XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: 7, load: 65))
        }
        let rest = workout.restEndsAt
        let logged = workout.session.exercises[0].workoutSessionSets
        XCTAssertTrue(workout.clearSet(logged[0], exerciseID: exercise.id))
        XCTAssertEqual(workout.restEndsAt, rest)
        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        XCTAssertFalse(workout.clearSet(logged[1], exerciseID: exercise.id))
        let state = try XCTUnwrap(box.state)
        XCTAssertEqual(state.session.exercises[0].workoutSessionSets[0].completionState, .notPerformed)
        XCTAssertEqual(state.pendingSetUpdates.first?.payload.completionState, .notPerformed)
        XCTAssertEqual(state.session.exercises[0].workoutSessionSets[1], logged[1])
    }

    @MainActor
    func testOfflineClearThenSwapSendsOriginalClearBeforeReplacementReps() async throws {
        var template = offlineWorkoutTemplateFixture()
        let option = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        template.slots[0].exerciseOptions.append(option)
        var session = try WorkoutSessionDraft(template: template).session
        var set = session.exercises[0].workoutSessionSets[0]
        set.lockVersion = 1
        set.actualReps = 7
        set.actualLoadValue = 70
        set.completedAt = session.startedAt
        set.completionState = .completed
        session.exercises[0].workoutSessionSets[0] = set
        let id = session.exercises[0].id
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let workout = ActiveWorkoutViewModel(session: session, workoutTemplate: template, store: store)
        XCTAssertTrue(workout.clearSet(set, exerciseID: id))
        XCTAssertTrue(workout.queueSwap(to: option.exercise, option: option))
        var replacement = try XCTUnwrap(workout.selectedExercise)
        XCTAssertTrue(workout.record(set: replacement.workoutSessionSets[0], exerciseID: id, reps: 8, load: 105))

        var actions: [String] = []
        let resumed = ActiveWorkoutViewModel(
            session: session, store: store,
            updateWorkoutSessionExercise: { _, _ in
                actions.append("swap")
                replacement.workoutSessionSets[0].lockVersion = 3
                return replacement
            },
            updateWorkoutSessionSet: { _, payload in
                actions.append(payload.completionState.rawValue)
                var result = replacement.workoutSessionSets[0]
                XCTAssertEqual(payload.lockVersion, payload.completionState == .pending ? 1 : 3)
                result.lockVersion = payload.lockVersion + 1
                result.actualReps = payload.actualReps
                result.actualLoadValue = payload.actualLoadValue
                result.completionState = payload.completionState
                result.completedAt = payload.completedAt
                return result
            }
        )
        await resumed.retryPendingSync()
        XCTAssertEqual(actions, ["pending", "swap", "completed"])
        XCTAssertEqual(resumed.selectedExercise?.selectedExerciseID, option.exerciseID)
        XCTAssertEqual(resumed.selectedExercise?.workoutSessionSets[0].actualReps, 8)
        XCTAssertEqual(resumed.pendingSyncCount, 0)
    }

    @MainActor
    func testActiveWorkoutSkipExercisePreservesPerformedSetsAndQueuesRemainingSets() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        var session = workoutSessionFixture()
        session.exercises[0].workoutSessionSets[0].actualReps = 7
        session.exercises[0].workoutSessionSets[0].actualLoadValue = 65
        session.exercises[0].workoutSessionSets[0].completionState = .completed
        session.exercises[0].workoutSessionSets[0].completedAt = "2026-10-03T12:00:00.000Z"
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionSet: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let didSkip = await viewModel.skipSelectedExercise()

        XCTAssertTrue(didSkip)
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.session.exercises[0].status, .completed)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .completed)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[1].completionState, .notPerformed)
        XCTAssertEqual(box.state?.pendingSetUpdates.count, 1)
        XCTAssertEqual(box.state?.pendingSetUpdates.first?.payload.completionState, .notPerformed)
        XCTAssertNil(box.state?.pendingSetUpdates.first?.payload.actualReps)
        XCTAssertNil(box.state?.pendingSetUpdates.first?.payload.completedAt)
    }

    @MainActor
    func testActiveWorkoutCancelPersistsLocallyWhenServerIsUnavailable() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let session = workoutSessionFixture()
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSession: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let didCancel = await viewModel.cancelWorkout()

        XCTAssertTrue(didCancel)
        XCTAssertEqual(viewModel.errorMessage, "Workout saved locally. Cancel sync pending.")
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.session.status, .canceled)
        XCTAssertNil(viewModel.session.completedAt)
        XCTAssertEqual(viewModel.session.canceledAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(box.state?.pendingSessionUpdate?.payload.status, .canceled)
        XCTAssertEqual(box.state?.pendingSessionUpdate?.payload.canceledAt, "1970-01-01T00:00:00.000Z")
    }

    func testTrainingOrderOnlyMovesFullyResolvedExercisesAndNeverRewritesPositions() {
        var session = workoutSessionFixture()
        var second = workoutSessionFixture().exercises[0]
        second.position = 2
        var third = workoutSessionFixture().exercises[0]
        third.position = 3
        session.exercises += [second, third]
        XCTAssertEqual(session.trainingOrder.map(\.position), [1, 2, 3])
        session.exercises[0].workoutSessionSets[0].completionState = .completed
        XCTAssertEqual(session.trainingOrder.map(\.position), [1, 2, 3])
        session.exercises[0].workoutSessionSets[1].completionState = .attemptedButTargetNotMet
        XCTAssertEqual(session.trainingOrder.map(\.position), [2, 3, 1])
        session.exercises[1].workoutSessionSets[0].completionState = .notPerformed
        session.exercises[1].workoutSessionSets[1].completionState = .notPerformed
        XCTAssertEqual(session.trainingOrder.map(\.position), [3, 1, 2])
        XCTAssertEqual(session.exercises.map(\.position), [1, 2, 3])
    }

    @MainActor
    func testSavedAlternativesAndLibraryAreDistinctBeforeLogging() throws {
        var template = offlineWorkoutTemplateFixture()
        let alternative = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        template.slots[0].exerciseOptions.append(alternative)
        let draft = try WorkoutSessionDraft(template: template)
        let workout = ActiveWorkoutViewModel(
            session: draft.session, workoutTemplate: template, store: activeWorkoutStore(box: ActiveWorkoutStoreBox(state: nil))
        )
        func item(_ id: UUID, archived: Bool = false) -> Exercise {
            Exercise(
                id: id, name: "Exercise", primaryMuscleGroup: "Legs", secondaryMuscleGroups: [],
                loadType: .lb, notes: nil, externalURL: nil, archivedAt: archived ? "2026-01-01" : nil,
                createdAt: "", updatedAt: "", lockVersion: 0
            )
        }
        let library = item(UUID())
        let choices = workout.libraryChoices(from: [
            item(template.slots[0].defaultExerciseID), item(alternative.exerciseID), item(UUID(), archived: true), library
        ])
        XCTAssertEqual(workout.substitutionOptions(from: []), [alternative])
        XCTAssertTrue(workout.substitutionOptions(from: [item(alternative.exerciseID, archived: true)]).isEmpty)
        XCTAssertEqual(workout.substitutionOptions(from: [item(alternative.exerciseID)]), [alternative])
        XCTAssertEqual(choices, [library])
        let exercise = try XCTUnwrap(workout.selectedExercise)
        XCTAssertTrue(workout.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: 7, load: 70))
        XCTAssertFalse(workout.queueSwap(to: alternative.exercise, option: alternative))
        XCTAssertEqual(workout.selectedExercise?.selectedExerciseID, exercise.selectedExerciseID)
    }

    @MainActor
    func testOfflineLibrarySwapSurvivesReopenAndSyncsBeforeReps() async throws {
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        let slot = template.slots[0]
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        try store.save(ActiveWorkoutState(
            session: draft.session, workoutTemplate: template,
            pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload)
        ))
        let option = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        let workout = ActiveWorkoutViewModel(
            session: draft.session, store: store,
            createWorkoutSession: { _ in throw URLError(.notConnectedToInternet) }
        )
        XCTAssertTrue(workout.queueSwap(to: option.exercise))
        let row = try XCTUnwrap(workout.selectedExercise)
        XCTAssertNil(row.workoutSessionSets[0].plannedLoadValue)
        XCTAssertTrue(workout.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 6, load: 105))
        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        let queued = try XCTUnwrap(store.pendingWorkouts().first)
        XCTAssertEqual(queued.pendingSwapIDs, [row.id])
        XCTAssertEqual(queued.workoutTemplate, template)
        XCTAssertEqual(queued.session.exercises[0].selectedExerciseID, option.exerciseID)

        var calls: [String] = []
        let resumed = ActiveWorkoutViewModel(
            session: draft.session, store: ActiveWorkoutStore(database: database, legacyFileURL: nil),
            createWorkoutSession: { payload in
                calls.append("create")
                XCTAssertEqual(payload, draft.payload)
                return draft.session
            },
            updateWorkoutSession: { _, _ in
                calls.append("finish")
                return queued.session
            },
            updateWorkoutSessionExercise: { id, payload in
                calls.append("swap")
                XCTAssertEqual(payload.workoutTemplateExerciseOptionID, option.id)
                XCTAssertEqual(id, row.id)
                var remote = row
                remote.workoutTemplateExerciseOptionID = option.id
                remote.lockVersion = 1
                remote.workoutSessionSets[0].lockVersion = 1
                return remote
            },
            updateWorkoutSessionSet: { _, payload in
                calls.append("set")
                XCTAssertEqual(payload.lockVersion, 1)
                XCTAssertEqual(payload.actualReps, 6)
                XCTAssertEqual(payload.actualLoadValue, 105)
                return queued.session.exercises[0].workoutSessionSets[0]
            },
            createExerciseOption: { payload in
                calls.append("option")
                XCTAssertEqual(payload.workoutTemplateSlotID, slot.id)
                XCTAssertEqual(payload.exerciseID, option.exerciseID)
                XCTAssertNil(payload.exercise)
                XCTAssertNil(payload.progressionIncrement)
                XCTAssertNil(payload.startingLoadValue)
                return option
            }
        )
        await resumed.retryPendingSync()
        XCTAssertEqual(calls, ["create", "option", "swap", "set", "finish"])
        XCTAssertTrue(try store.pendingWorkouts().isEmpty)
        XCTAssertEqual(store.recentWorkouts().sessions.first?.exercises[0].selectedExerciseID, option.exerciseID)
    }

    @MainActor
    func testSwapConflictKeepsResultsLocalAndNeverPostsThemAgainstTheOldExercise() async throws {
        var template = offlineWorkoutTemplateFixture()
        var option = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Leg Press")
        option.plannedSessionSets = [
            WorkoutTemplateSessionSetPlan(
                workoutTemplateSetPrescriptionID: template.slots[0].setPrescriptions[0].id, plannedLoadValue: 90
            )
        ]
        template.slots[0].exerciseOptions.append(option)
        let draft = try WorkoutSessionDraft(template: template)
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let workout = ActiveWorkoutViewModel(
            session: draft.session, workoutTemplate: template, store: store,
            getWorkoutSession: { _ in draft.session },
            updateWorkoutSessionExercise: { _, _ in throw WorkoutSessionAPIError.requestFailed(statusCode: 409) },
            updateWorkoutSessionSet: { _, _ in
                XCTFail("A failed swap must block its set updates.")
                throw URLError(.badServerResponse)
            }
        )
        XCTAssertTrue(workout.queueSwap(to: option.exercise, option: option))
        let row = try XCTUnwrap(workout.selectedExercise)
        XCTAssertEqual(row.workoutSessionSets[0].plannedLoadValue, 90)
        XCTAssertTrue(workout.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 6, load: 90))
        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        let pending = try XCTUnwrap(store.pendingWorkouts().first)
        XCTAssertTrue(pending.needsAttention)
        XCTAssertEqual(pending.pendingSwapIDs, [row.id])
        XCTAssertEqual(pending.pendingSetUpdates.first?.payload.actualReps, 6)
        XCTAssertEqual(pending.session.exercises[0].selectedExerciseID, option.exerciseID)
    }

    @MainActor
    func testLostSwapReplyRecognizesSameAlternativeAndPreservesRepsLoggedDuringSync() async throws {
        var template = offlineWorkoutTemplateFixture()
        let option = workoutTemplateExerciseOptionFixture(exerciseID: UUID(), name: "Single Leg Press")
        template.slots[0].exerciseOptions.append(option)
        let draft = try WorkoutSessionDraft(template: template)
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        var remote = draft.session
        remote.exercises[0].selectedExerciseID = option.exerciseID
        remote.exercises[0].selectedExercise = WorkoutSessionExerciseSummary(
            id: option.exerciseID, name: option.exercise.name, loadType: option.exercise.loadType
        )
        remote.exercises[0].workoutTemplateExerciseOptionID = option.id
        remote.exercises[0].workoutSessionSets[0].lockVersion = 2
        var logDuringSwap: (() -> Void)?
        let workout = ActiveWorkoutViewModel(
            session: draft.session, workoutTemplate: template, store: store,
            getWorkoutSession: { _ in remote },
            updateWorkoutSessionExercise: { _, _ in
                logDuringSwap?()
                throw WorkoutSessionAPIError.requestFailed(statusCode: 409)
            },
            updateWorkoutSessionSet: { _, payload in
                XCTAssertEqual(payload.lockVersion, 2)
                XCTAssertEqual(payload.actualReps, 9)
                throw URLError(.notConnectedToInternet)
            }
        )
        XCTAssertTrue(workout.queueSwap(to: option.exercise, option: option))
        let row = try XCTUnwrap(workout.selectedExercise)
        logDuringSwap = { [unowned workout] in
            XCTAssertTrue(workout.record(set: row.workoutSessionSets[0], exerciseID: row.id, reps: 9, load: 85))
        }
        await workout.retryPendingSync()
        let saved = try XCTUnwrap(store.loadActive())
        XCTAssertTrue(saved.pendingSwapIDs.isEmpty)
        XCTAssertEqual(saved.pendingSetUpdates.first?.payload.lockVersion, 2)
        XCTAssertEqual(saved.session.exercises[0].workoutSessionSets[0].actualReps, 9)
        XCTAssertEqual(saved.session.exercises[0].workoutSessionSets[0].actualLoadValue, 85)
    }

    @MainActor
    func testMissingLibraryExerciseKeepsFinishedSwapForAttention() async throws {
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let workout = ActiveWorkoutViewModel(
            session: draft.session, workoutTemplate: template, store: store,
            updateWorkoutSession: { _, _ in
                XCTFail("Finish must wait until the swap is resolved.")
                throw URLError(.badServerResponse)
            },
            createExerciseOption: { _ in throw WorkoutTemplateAPIError.rejected(statusCode: 404) }
        )
        let chosen = templateExerciseSummary(id: UUID(), name: "Leg Press")
        XCTAssertTrue(workout.queueSwap(to: chosen))
        let exercise = try XCTUnwrap(workout.selectedExercise)
        XCTAssertTrue(workout.record(set: exercise.workoutSessionSets[0], exerciseID: exercise.id, reps: 7, load: 90))
        let finished = await workout.finishWorkout()
        XCTAssertTrue(finished)
        let pending = try XCTUnwrap(store.pendingWorkouts().first)
        XCTAssertTrue(pending.needsAttention)
        XCTAssertEqual(pending.session.exercises[0].selectedExerciseID, chosen.id)
        XCTAssertEqual(pending.pendingSetUpdates.first?.payload.actualReps, 7)
    }

    @MainActor
    func testActiveWorkoutSubstitutesPendingExerciseAndPersistsServerPlan() async {
        let templateID = UUID()
        let slotID = UUID()
        let option = workoutTemplateExerciseOptionFixture(
            exerciseID: UUID(),
            name: "Incline Smith Press"
        )
        var session = workoutSessionFixture(templateID: templateID)
        session.exercises[0].workoutTemplateSlotID = slotID
        session.exercises[0].lockVersion = 4
        let box = ActiveWorkoutStoreBox(state: nil)
        let template = workoutTemplateFixture(
            id: templateID,
            slotID: slotID,
            exerciseOptions: [option]
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            workoutTemplate: template,
            store: activeWorkoutStore(box: box),
            updateWorkoutSessionExercise: { id, payload in
                XCTAssertEqual(id, session.exercises[0].id)
                XCTAssertEqual(payload.workoutTemplateExerciseOptionID, option.id)
                XCTAssertEqual(payload.lockVersion, 4)

                var updatedExercise = session.exercises[0]
                updatedExercise.workoutTemplateExerciseOptionID = option.id
                updatedExercise.selectedExerciseID = option.exerciseID
                updatedExercise.selectedExercise = WorkoutSessionExerciseSummary(
                    id: option.exerciseID,
                    name: option.exercise.name,
                    loadType: option.exercise.loadType
                )
                updatedExercise.plannedWorkingLoadValue = 80
                updatedExercise.progressionIncrement = 10
                updatedExercise.lockVersion = 5
                updatedExercise.workoutSessionSets[0].plannedLoadValue = 80
                updatedExercise.workoutSessionSets[1].plannedLoadValue = 80
                return updatedExercise
            }
        )

        XCTAssertTrue(viewModel.queueSwap(to: option.exercise, option: option))
        await viewModel.retryPendingSync()

        XCTAssertEqual(viewModel.session.exercises[0].selectedExercise.name, "Incline Smith Press")
        XCTAssertEqual(viewModel.session.exercises[0].plannedWorkingLoadValue, 80)
        XCTAssertEqual(viewModel.session.exercises[0].lockVersion, 5)
        XCTAssertEqual(box.state?.session, viewModel.session)
    }

    @MainActor
    func testActiveWorkoutCreatesAndSelectsNewSubstitute() async {
        let templateID = UUID()
        let slotID = UUID()
        let exerciseID = UUID()
        let createdOption = workoutTemplateExerciseOptionFixture(
            exerciseID: exerciseID,
            name: "Incline Machine Press"
        )
        var session = workoutSessionFixture(templateID: templateID)
        session.exercises[0].workoutTemplateSlotID = slotID
        let template = workoutTemplateFixture(id: templateID, slotID: slotID)
        let box = ActiveWorkoutStoreBox(state: nil)
        var form = ExerciseFormState()
        let library = LibrarySync(store: WorkoutConfigurationStore(database: try! FitnessLocalDatabase(isStoredInMemoryOnly: true)),
                                  upload: { $0.exercise })
        form.name = "Incline Machine Press"
        form.primaryMuscleGroup = "Chest"
        form.loadType = .machineStack
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            workoutTemplate: template,
            store: activeWorkoutStore(box: box),
            library: library,
            updateWorkoutSessionExercise: { _, payload in
                XCTAssertEqual(payload.workoutTemplateExerciseOptionID, createdOption.id)
                var updatedExercise = session.exercises[0]
                updatedExercise.workoutTemplateExerciseOptionID = createdOption.id
                updatedExercise.selectedExerciseID = createdOption.exerciseID
                updatedExercise.selectedExercise = WorkoutSessionExerciseSummary(
                    id: createdOption.exerciseID,
                    name: createdOption.exercise.name,
                    loadType: createdOption.exercise.loadType
                )
                updatedExercise.lockVersion += 1
                return updatedExercise
            },
            createExerciseOption: { payload in
                XCTAssertEqual(payload.workoutTemplateSlotID, slotID)
                XCTAssertEqual(payload.exerciseID, exerciseID)
                XCTAssertNil(payload.exercise)
                XCTAssertEqual(payload.startingLoadValue, 80)
                XCTAssertEqual(payload.progressionIncrement, 10)
                return createdOption
            }
        )

        let didAdd = await viewModel.addAndSelectSubstitute(
            exerciseID: exerciseID,
            form: form,
            startingLoadValue: 80,
            progressionIncrement: 10
        )

        XCTAssertTrue(didAdd)
        await viewModel.retryPendingSync()
        XCTAssertEqual(viewModel.session.exercises[0].selectedExercise.name, "Incline Machine Press")
        XCTAssertTrue(viewModel.workoutTemplate?.slots[0].exerciseOptions.contains(createdOption) == true)
        XCTAssertEqual(box.state?.session, viewModel.session)
    }

    @MainActor
    func testActiveWorkoutFinishPersistsLocallyWhenServerIsUnavailable() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        var session = workoutSessionFixture()
        session.exercises[0].workoutSessionSets[0].actualReps = 7
        session.exercises[0].workoutSessionSets[0].actualLoadValue = 65
        session.exercises[0].workoutSessionSets[0].completionState = .completed
        session.exercises[0].workoutSessionSets[0].completedAt = "2026-10-03T12:00:00.000Z"
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSession: { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )

        let didFinish = await viewModel.finishWorkout()

        XCTAssertTrue(didFinish)
        XCTAssertEqual(viewModel.errorMessage, "Workout saved locally. Finish sync pending.")
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.session.status, .completed)
        XCTAssertEqual(viewModel.session.completedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(viewModel.session.exercises[0].status, .completed)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[0].completionState, .completed)
        XCTAssertEqual(viewModel.session.exercises[0].workoutSessionSets[1].completionState, .notPerformed)
        XCTAssertEqual(box.state?.session.status, .completed)
        XCTAssertEqual(box.state?.pendingSessionUpdate?.payload.lockVersion, session.lockVersion)
    }

    @MainActor
    func testActiveWorkoutFinishDoesNotSyncCompletionWhenSyncIssueExists() async {
        let session = workoutSessionFixture()
        let firstSet = session.exercises[0].workoutSessionSets[0]
        let pendingPayload = WorkoutSessionSetUpdatePayload(
            actualReps: 7,
            actualLoadValue: 65,
            completionState: .completed,
            completedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: firstSet.lockVersion
        )
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                syncIssues: [
                    WorkoutSessionSetSyncIssue(
                        setID: firstSet.id,
                        payload: pendingPayload,
                        statusCode: 409
                    )
                ]
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSession: { _, _ in
                XCTFail("Completion sync should wait until set sync issues are resolved.")
                throw ActiveWorkoutStoreFailure.failed
            }
        )

        let didFinish = await viewModel.finishWorkout()

        XCTAssertTrue(didFinish)
        XCTAssertEqual(viewModel.errorMessage, "Some set syncs need attention.")
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.syncIssueCount, 1)
        XCTAssertEqual(viewModel.session.status, .completed)
        XCTAssertEqual(box.state?.session.status, .completed)
        XCTAssertEqual(box.state?.pendingSessionUpdate?.payload.lockVersion, session.lockVersion)
        XCTAssertEqual(box.state?.syncIssues.count, 1)
    }

    @MainActor
    func testActiveWorkoutRetryPreservesPendingCompletionWhenSetSyncSucceedsBeforeFinishSyncFailure() async {
        var session = workoutSessionFixture()
        let firstSet = session.exercises[0].workoutSessionSets[0]
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: firstSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: firstSet.lockVersion
            )
        )
        session.exercises[0].workoutSessionSets[0].actualReps = pendingUpdate.payload.actualReps
        session.exercises[0].workoutSessionSets[0].actualLoadValue = pendingUpdate.payload.actualLoadValue
        session.exercises[0].workoutSessionSets[0].completionState = pendingUpdate.payload.completionState
        session.exercises[0].workoutSessionSets[0].completedAt = pendingUpdate.payload.completedAt
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: session,
                pendingSetUpdates: [pendingUpdate]
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSession: { _, _ in
                throw URLError(.notConnectedToInternet)
            },
            updateWorkoutSessionSet: { id, payload in
                XCTAssertEqual(id, pendingUpdate.setID)
                XCTAssertEqual(payload, pendingUpdate.payload)

                var syncedSet = firstSet
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion = payload.lockVersion + 1
                return syncedSet
            }
        )

        let didFinish = await viewModel.finishWorkout()

        XCTAssertTrue(didFinish)
        XCTAssertEqual(viewModel.errorMessage, "Workout saved locally. Finish sync pending.")
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.syncIssueCount, 0)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.pendingSessionUpdate?.payload.lockVersion, session.lockVersion)
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].lockVersion, firstSet.lockVersion + 1)
    }

    @MainActor
    func testActiveWorkoutFinishSyncClearsLocalActiveWorkoutState() async {
        let box = ActiveWorkoutStoreBox(state: nil)
        let session = workoutSessionFixture()
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            updateWorkoutSession: { id, payload in
                XCTAssertEqual(id, session.id)
                XCTAssertEqual(payload.status, .completed)
                XCTAssertEqual(payload.completedAt, "1970-01-01T00:00:00.000Z")
                XCTAssertEqual(payload.lockVersion, session.lockVersion)

                let completedAt = try XCTUnwrap(payload.completedAt)
                var syncedSession = session.finishingForTest(completedAt: completedAt)
                syncedSession.lockVersion = payload.lockVersion + 1
                return syncedSession
            }
        )

        let didFinish = await viewModel.finishWorkout()

        XCTAssertTrue(didFinish)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.session.status, .completed)
        XCTAssertEqual(viewModel.session.lockVersion, 1)
        XCTAssertNil(box.state)
    }

    @MainActor
    func testActiveWorkoutRetryClearsPendingCompletionWhenServerAlreadyFinishedSession() async {
        let session = workoutSessionFixture()
        let completedAt = "2026-10-03T12:45:00.000Z"
        let pendingCompletion = PendingWorkoutSessionUpdate(
            sessionID: session.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: completedAt,
                lockVersion: session.lockVersion
            )
        )
        let localCompletedSession = session.finishingForTest(completedAt: completedAt)
        var serverCompletedSession = localCompletedSession
        serverCompletedSession.lockVersion = session.lockVersion + 1
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: localCompletedSession,
                pendingSessionUpdate: pendingCompletion
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            getWorkoutSession: { id in
                XCTAssertEqual(id, session.id)
                return serverCompletedSession
            },
            updateWorkoutSession: { id, payload in
                XCTAssertEqual(id, session.id)
                XCTAssertEqual(payload, pendingCompletion.payload)
                throw WorkoutSessionAPIError.requestFailed(statusCode: 409)
            }
        )

        await viewModel.retryPendingSessionUpdate()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertEqual(viewModel.session.status, .completed)
        XCTAssertEqual(viewModel.session.lockVersion, 1)
        XCTAssertNil(box.state)
    }

    @MainActor
    func testActiveWorkoutRetryKeepsPendingCompletionWhenServerFinishConflicts() async {
        let session = workoutSessionFixture()
        let completedAt = "2026-10-03T12:45:00.000Z"
        let pendingCompletion = PendingWorkoutSessionUpdate(
            sessionID: session.id,
            payload: WorkoutSessionStatusPayload(
                status: .completed,
                completedAt: completedAt,
                lockVersion: session.lockVersion
            )
        )
        let localCompletedSession = session.finishingForTest(completedAt: completedAt)
        var serverCompletedSession = localCompletedSession
        serverCompletedSession.completedAt = "2026-10-03T12:50:00.000Z"
        serverCompletedSession.lockVersion = session.lockVersion + 1
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: localCompletedSession,
                pendingSessionUpdate: pendingCompletion
            )
        )
        let viewModel = ActiveWorkoutViewModel(
            session: session,
            store: activeWorkoutStore(box: box),
            getWorkoutSession: { id in
                XCTAssertEqual(id, session.id)
                return serverCompletedSession
            },
            updateWorkoutSession: { _, _ in
                throw WorkoutSessionAPIError.requestFailed(statusCode: 409)
            }
        )

        await viewModel.retryPendingSessionUpdate()

        XCTAssertEqual(viewModel.errorMessage, "Workout finish sync needs attention.")
        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertEqual(viewModel.session.completedAt, completedAt)
        XCTAssertEqual(box.state?.pendingSessionUpdate, pendingCompletion)
    }

    @MainActor
    func testWorkoutTemplatesStartWorkoutPersistsClientSnapshotBeforeNetworkSync() async throws {
        let template = offlineWorkoutTemplateFixture()
        let box = ActiveWorkoutStoreBox(state: nil)
        let identifiers = [UUID(), UUID(), UUID()]
        var remainingIdentifiers = identifiers
        let viewModel = WorkoutTemplatesViewModel(
            activeWorkoutStore: activeWorkoutStore(box: box),
            now: { Date(timeIntervalSince1970: 0) },
            makeID: { remainingIdentifiers.removeFirst() }
        )

        let startedSession = await viewModel.startWorkout(template: template)
        let session = try XCTUnwrap(startedSession)

        XCTAssertEqual(session.id, identifiers[0])
        XCTAssertEqual(session.exercises[0].id, identifiers[1])
        XCTAssertEqual(session.exercises[0].workoutSessionSets[0].id, identifiers[2])
        XCTAssertEqual(session.startedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(viewModel.activeSession, session)
        XCTAssertEqual(viewModel.activeWorkoutTemplate, template)
        XCTAssertEqual(box.state?.session, session)
        XCTAssertEqual(box.state?.workoutTemplate, template)
        XCTAssertEqual(box.state?.pendingSessionCreation?.payload.id, session.id)
    }

    @MainActor
    func testActiveWorkoutCreatesServerSnapshotBeforeReplayingSetUpdates() async throws {
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        let set = draft.session.exercises[0].workoutSessionSets[0]
        let pendingSetUpdate = PendingWorkoutSessionSetUpdate(
            setID: set.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 8,
                actualLoadValue: 70,
                completionState: .completed,
                completedAt: "2026-10-03T12:30:00.000Z",
                lockVersion: set.lockVersion
            )
        )
        var localSession = draft.session
        localSession.exercises[0].workoutSessionSets[0].actualReps = pendingSetUpdate.payload.actualReps
        localSession.exercises[0].workoutSessionSets[0].actualLoadValue = pendingSetUpdate.payload.actualLoadValue
        localSession.exercises[0].workoutSessionSets[0].completionState = pendingSetUpdate.payload.completionState
        localSession.exercises[0].workoutSessionSets[0].completedAt = pendingSetUpdate.payload.completedAt
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: localSession,
                workoutTemplate: template,
                pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload),
                pendingSetUpdates: [pendingSetUpdate]
            )
        )
        var didCreateSession = false
        let viewModel = ActiveWorkoutViewModel(
            session: localSession,
            workoutTemplate: template,
            store: activeWorkoutStore(box: box),
            createWorkoutSession: { payload in
                XCTAssertEqual(payload, draft.payload)
                didCreateSession = true
                return draft.session
            },
            updateWorkoutSessionSet: { id, payload in
                XCTAssertTrue(didCreateSession)
                XCTAssertEqual(id, set.id)
                XCTAssertEqual(payload, pendingSetUpdate.payload)
                var syncedSet = set
                syncedSet.actualReps = payload.actualReps
                syncedSet.actualLoadValue = payload.actualLoadValue
                syncedSet.completionState = payload.completionState
                syncedSet.completedAt = payload.completedAt
                syncedSet.lockVersion += 1
                return syncedSet
            }
        )

        XCTAssertEqual(viewModel.pendingSyncCount, 2)

        await viewModel.retryPendingSync()

        XCTAssertTrue(didCreateSession)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNil(box.state?.pendingSessionCreation)
        XCTAssertEqual(box.state?.pendingSetUpdates, [])
        XCTAssertEqual(box.state?.session.exercises[0].workoutSessionSets[0].lockVersion, 1)
    }

    @MainActor
    func testActiveWorkoutRetriesSessionCreationWithoutReplacingLocalProgress() async throws {
        let template = offlineWorkoutTemplateFixture()
        let draft = try WorkoutSessionDraft(template: template)
        var localSession = draft.session
        localSession.exercises[0].workoutSessionSets[0].actualReps = 8
        localSession.exercises[0].workoutSessionSets[0].actualLoadValue = 70
        localSession.exercises[0].workoutSessionSets[0].completionState = .completed
        localSession.exercises[0].workoutSessionSets[0].completedAt = "2026-10-03T12:30:00.000Z"
        let box = ActiveWorkoutStoreBox(
            state: ActiveWorkoutState(
                session: localSession,
                workoutTemplate: template,
                pendingSessionCreation: PendingWorkoutSessionCreation(payload: draft.payload)
            )
        )
        var attemptCount = 0
        let viewModel = ActiveWorkoutViewModel(
            session: localSession,
            workoutTemplate: template,
            store: activeWorkoutStore(box: box),
            createWorkoutSession: { _ in
                attemptCount += 1
                if attemptCount == 1 {
                    throw URLError(.notConnectedToInternet)
                }
                return draft.session
            }
        )

        await viewModel.retryPendingSessionCreation()

        XCTAssertEqual(viewModel.pendingSyncCount, 1)
        XCTAssertNil(viewModel.errorMessage) // The workout is available without a connection.
        XCTAssertNotNil(box.state?.pendingSessionCreation)

        await viewModel.retryPendingSessionCreation()

        XCTAssertEqual(attemptCount, 2)
        XCTAssertEqual(viewModel.pendingSyncCount, 0)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.session, localSession)
        XCTAssertEqual(box.state?.session, localSession)
        XCTAssertNil(box.state?.pendingSessionCreation)
    }

    @MainActor
    func testWorkoutTemplatesStartWorkoutDoesNotOverwriteExistingActiveWorkoutState() async throws {
        let existingSession = workoutSessionFixture()
        let existingSet = existingSession.exercises[0].workoutSessionSets[0]
        let pendingUpdate = PendingWorkoutSessionSetUpdate(
            setID: existingSet.id,
            payload: WorkoutSessionSetUpdatePayload(
                actualReps: 7,
                actualLoadValue: 65,
                completionState: .completed,
                completedAt: "2026-10-03T12:00:00.000Z",
                lockVersion: existingSet.lockVersion
            )
        )
        let existingState = ActiveWorkoutState(
            session: existingSession,
            pendingSetUpdates: [pendingUpdate],
            syncIssues: [
                WorkoutSessionSetSyncIssue(
                    setID: existingSet.id,
                    payload: pendingUpdate.payload,
                    statusCode: 409
                )
            ]
        )
        let box = ActiveWorkoutStoreBox(state: existingState)
        let viewModel = WorkoutTemplatesViewModel(
            activeWorkoutStore: activeWorkoutStore(box: box)
        )

        let startedSession = await viewModel.startWorkout(template: workoutTemplateFixture())

        XCTAssertNil(startedSession)
        XCTAssertNil(viewModel.startingTemplateID)
        XCTAssertEqual(viewModel.activeSession, existingSession)
        XCTAssertEqual(viewModel.errorMessage, "Finish or cancel the active workout before starting another.")
        XCTAssertEqual(box.state, existingState)
    }

    @MainActor
    func testSignInUsesWebPasswordAndSignOutRevokesOnlySavedSession() async throws {
        let requestBox = URLRequestBox()
        let owner = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        var saved: APICredentials?
        var remembered: SessionUser?
        var changes = 0
        let settings = ConnectionSettingsViewModel(
            client: .stubbed,
            loadCredentials: { nil },
            saveCredentials: { saved = $0 },
            clearCredentials: { saved = nil },
            rememberedServer: nil,
            rememberedUser: nil,
            remember: { remembered = $0 }
        )
        settings.onCredentialsChange = { changes += 1 }
        let data = Data("""
        {"user":{"id":"\(owner.id)","email_address":"owner@example.com"}}
        """.utf8)
        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let status = request.httpMethod == "POST" ? 201 : 204
            let headers = ["Set-Cookie": "fitness_session=abc%2Bxyz%3D; path=/; HttpOnly; Secure; SameSite=Strict"]
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, data)
        }
        defer { URLProtocolStub.requestHandler = nil }
        settings.serverURL = " HTTPS://fitness.example/ "
        settings.email = " owner@example.com "
        settings.password = " keep spaces "
        await settings.signIn()

        let post = try XCTUnwrap(requestBox.request)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.absoluteString, "https://fitness.example/api/v1/session")
        XCTAssertNil(post.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(post.httpShouldHandleCookies)
        let payload = try XCTUnwrap(post.httpBody ?? post.httpBodyStream?.readData())
        let decoded = try JSONDecoder().decode([String: [String: String]].self, from: payload)
        XCTAssertEqual(decoded["session"], ["email_address": "owner@example.com", "password": " keep spaces "])
        XCTAssertEqual(saved?.secret, .sessionCookie("abc%2Bxyz%3D"))
        XCTAssertNil(post.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(remembered, owner)
        XCTAssertTrue(settings.password.isEmpty)
        XCTAssertTrue(settings.hasCredentials)
        XCTAssertEqual(changes, 1)

        await settings.signOut()
        XCTAssertNil(saved)
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertEqual(settings.serverURL, "https://fitness.example")
        XCTAssertEqual(settings.email, owner.emailAddress)
        XCTAssertEqual(requestBox.request?.httpMethod, "DELETE")
        XCTAssertEqual(requestBox.request?.url?.path, "/api/v1/session")
        XCTAssertEqual(requestBox.request?.value(forHTTPHeaderField: "Cookie"), "fitness_session=abc%2Bxyz%3D")
        XCTAssertNil(requestBox.request?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(changes, 2)
    }

    @MainActor
    func testSignInRejectsInsecureOrAmbiguousAddressesBeforeSendingPassword() async {
        let settings = ConnectionSettingsViewModel(client: .stubbed, loadCredentials: { nil }, rememberedServer: nil)
        settings.email = "owner@example.com"
        settings.password = "secret"
        for unsafe in ["http://fitness.example", "https://owner@host", "https://host?token=x", "https://host#fragment"] {
            settings.serverURL = unsafe
            await settings.signIn()
            XCTAssertFalse(settings.hasCredentials)
            XCTAssertTrue(settings.errorMessage?.contains("HTTPS") == true)
        }
        XCTAssertEqual(APIConfiguration.normalizedServerURL(from: " HTTP://LOCALHOST:3000/ ")?.absoluteString, "http://localhost:3000")
        XCTAssertThrowsError(try APIConfiguration(loadCredentials: { nil }).makeRequest(path: "/api/v1/exercises"))
    }

    @MainActor
    func testBadPasswordNeverStoresCredentials() async {
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { nil }, saveCredentials: { _ in XCTFail() }, rememberedServer: nil
        )
        URLProtocolStub.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { URLProtocolStub.requestHandler = nil }
        settings.serverURL = "https://fitness.example"
        settings.email = "owner@example.com"
        settings.password = "incorrect"
        await settings.signIn()
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertTrue(settings.password.isEmpty)
        XCTAssertEqual(settings.errorMessage, "Email or password is incorrect.")
    }

    func testStoredSessionStaysBoundToItsOriginalServer() throws {
        let original = URL(string: "https://fitness.example")!
        let login = APICredentials(serverURL: original, secret: .sessionCookie("saved"))
        let restored = try APICredentials.decode(
            JSONEncoder().encode(login), legacyServer: URL(string: "https://other.example")
        )
        XCTAssertEqual(restored, login)
        let request = try APIConfiguration { restored }.makeRequest(path: "/api/v1/session")
        XCTAssertEqual(request.url?.host, original.host)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "fitness_session=saved")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(try APICredentials.decode(Data("fitness_old".utf8), legacyServer: nil))
    }

    @MainActor
    func testLegacyLoginExchangesOnceAfterOfflineLaunchAndKeepsHealthConsent() async throws {
        let server = URL(string: "https://fitness.example")!
        let legacy = try XCTUnwrap(APICredentials.decode(Data("fitness_old".utf8), legacyServer: server))
        let owner = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        var saved = legacy
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { saved }, saveCredentials: { saved = $0 },
            clearCredentials: { XCTFail() }, rememberedServer: server, rememberedUser: owner, remember: { _ in }
        )
        settings.onCredentialsChange = { XCTFail("Do not reset Health Sync during migration") }
        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        defer { URLProtocolStub.requestHandler = nil }
        await settings.refreshAccount()
        XCTAssertTrue(settings.hasCredentials)
        XCTAssertEqual(saved, legacy)
        URLProtocolStub.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fitness_old")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let headers = ["Set-Cookie": "fitness_session=upgraded; HttpOnly; Secure; Path=/"]
            return (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: headers)!,
                    try JSONEncoder().encode(["user": owner]))
        }
        await settings.refreshAccount()
        XCTAssertEqual(saved.secret, .sessionCookie("upgraded"))
        URLProtocolStub.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "fitness_session=upgraded")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONEncoder().encode(["user": owner]))
        }
        await settings.refreshAccount()
        XCTAssertTrue(settings.hasCredentials)
    }

    @MainActor
    func testMissingOrUnprotectedSessionCookieDoesNotSignIn() async throws {
        let owner = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { nil }, saveCredentials: { _ in XCTFail() }, rememberedServer: nil
        )
        settings.serverURL = "https://fitness.example"
        settings.email = owner.emailAddress
        defer { URLProtocolStub.requestHandler = nil }
        for header in ["other=value; HttpOnly", "fitness_session=unsafe", "fitness_session=; HttpOnly"] {
            URLProtocolStub.requestHandler = { request in
                (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil,
                                 headerFields: ["Set-Cookie": header])!, try JSONEncoder().encode(["user": owner]))
            }
            settings.password = "secret"
            await settings.signIn()
            XCTAssertFalse(settings.hasCredentials)
        }
    }

    @MainActor
    func testCookieLoginWorksOfflineAndOnlyConfirmedRevocationSignsOut() async throws {
        let existing = APICredentials(serverURL: URL(string: "https://fitness.example")!, secret: .sessionCookie("existing"))
        var cleared = false
        var profile: SessionUser?
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { existing }, saveCredentials: { _ in XCTFail() },
            clearCredentials: { cleared = true }, rememberedServer: nil, rememberedUser: nil, remember: { profile = $0 }
        )
        XCTAssertTrue(settings.hasCredentials)
        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        defer { URLProtocolStub.requestHandler = nil }
        await settings.refreshAccount()
        XCTAssertTrue(settings.hasCredentials)
        XCTAssertFalse(cleared)
        let user = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        URLProtocolStub.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "fitness_session=existing")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONEncoder().encode(["user": user]))
        }
        await settings.refreshAccount()
        XCTAssertEqual(profile, user)
        XCTAssertEqual(settings.email, user.emailAddress)
        XCTAssertFalse(cleared)
        URLProtocolStub.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
        }
        await settings.refreshAccount()
        XCTAssertTrue(cleared)
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertNotNil(settings.notice)
    }

    @MainActor
    func testRevokedSessionLeavesOfflineWorkRetryableAfterSameOwnerSignsIn() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let pending = try await logOfflineWorkout(offlineWorkoutTemplateFixture(), store: store, day: 1, reps: 8)
        let server = URL(string: "https://fitness.example")!
        let owner = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        var stored: APICredentials? = APICredentials(serverURL: server, secret: .sessionCookie("expired"))
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { stored }, saveCredentials: { stored = $0 },
            clearCredentials: { stored = nil }, rememberedServer: server, rememberedUser: owner, remember: { _ in }
        )

        try await ActiveWorkoutViewModel.retryFinishedWorkouts(store: store) { session, store in
            ActiveWorkoutViewModel(session: session, store: store, createWorkoutSession: { _ in
                throw WorkoutSessionAPIError.requestFailed(statusCode: 401)
            })
        }
        URLProtocolStub.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { URLProtocolStub.requestHandler = nil }
        await settings.refreshAccount()
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertNil(stored)

        URLProtocolStub.requestHandler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let headers = ["Set-Cookie": "fitness_session=replacement; HttpOnly; Secure; Path=/"]
            return (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: headers)!,
                    try JSONEncoder().encode(["user": owner]))
        }
        settings.password = "secret"
        await settings.signIn()
        XCTAssertTrue(settings.hasCredentials)
        XCTAssertEqual(stored?.secret, .sessionCookie("replacement"))
        let reopened = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let queued = try XCTUnwrap(reopened.pendingWorkouts().first)
        XCTAssertFalse(queued.needsAttention)
        XCTAssertEqual(queued.pendingSessionCreation?.id, pending.id)
        XCTAssertEqual(queued.pendingSetUpdates.first?.payload.actualReps, 8)
        XCTAssertEqual(queued.pendingSessionUpdate?.payload.status, .completed)
    }

    @MainActor
    func testOfflineSignOutPreservesPendingWorkAndRejectsAnotherOwner() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        let pending = try await logOfflineWorkout(offlineWorkoutTemplateFixture(), store: store, day: 1, reps: 8)
        let existing = APICredentials(serverURL: URL(string: "https://fitness.example")!, secret: .sessionCookie("existing"))
        var stored: APICredentials? = existing
        let owner = SessionUser(id: UUID(), emailAddress: "owner@example.com")
        let settings = ConnectionSettingsViewModel(
            client: .stubbed, loadCredentials: { stored }, saveCredentials: { stored = $0 },
            clearCredentials: { stored = nil }, rememberedServer: nil, rememberedUser: owner,
            remember: { _ in }, hasLocalWork: { try !store.pendingWorkouts().isEmpty }
        )
        URLProtocolStub.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        defer { URLProtocolStub.requestHandler = nil }
        await settings.signOut()
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertNil(stored)
        XCTAssertNotNil(settings.notice)
        settings.serverURL = "https://other.example"
        settings.password = "secret"
        await settings.signIn()
        XCTAssertTrue(settings.errorMessage?.contains("original server") == true)
        XCTAssertNil(stored)
        settings.serverURL = existing.serverURL.absoluteString
        let reply = #"{"user":{"id":"11111111-1111-1111-1111-111111111111","email_address":"other@example.com"}}"#
        URLProtocolStub.requestHandler = { request in
            let status = request.httpMethod == "POST" ? 201 : 204
            let headers = ["Set-Cookie": "fitness_session=abc%2Bxyz%3D; path=/; HttpOnly; Secure; SameSite=Strict"]
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, Data(reply.utf8))
        }
        await settings.signIn()
        XCTAssertFalse(settings.hasCredentials)
        XCTAssertNil(stored)
        XCTAssertTrue(settings.errorMessage?.contains("different account") == true)
        XCTAssertEqual(try store.pendingWorkouts().map(\.session), [pending])
    }


    func testRoutineAPIClientIncludesArchivedRoutinesForOfflineRestore() async throws {
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = RoutineAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let routine = routineFixture()

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let routines = try JSONSerialization.jsonObject(with: JSONEncoder().encode([routine]))
            let responseData = try JSONSerialization.data(withJSONObject: [
                "routines": routines,
                "meta": ["limit": 100, "offset": 0, "total": 1]
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let routines = try await apiClient.listRoutines()
        let request = try XCTUnwrap(requestBox.request)
        let queryItems = try XCTUnwrap(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        )

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/routines")
        XCTAssertEqual(request.timeoutInterval, 8)
        XCTAssertEqual(
            queryItems,
            [
                URLQueryItem(name: "status", value: "all"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "offset", value: "0")
            ]
        )
        XCTAssertEqual(routines, [routine])
    }

    func testRoutineAPIClientStartsSessionWithStableItemIdentifiers() async throws {
        let routineID = UUID()
        let routineItemID = UUID()
        let sessionID = UUID()
        let sessionItemID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = RoutineAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let payload = RoutineSessionStartPayload(
            id: sessionID,
            routineID: routineID,
            startedAt: "2026-10-07T12:00:00.000Z",
            items: [
                RoutineSessionItemStartPayload(
                    id: sessionItemID,
                    routineItemID: routineItemID
                )
            ]
        )
        let routineSession = routineSessionFixture(
            id: sessionID,
            routineID: routineID,
            itemID: sessionItemID,
            routineItemID: routineItemID
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (
                response,
                try JSONEncoder().encode(["routine_session": routineSession])
            )
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let startedSession = try await apiClient.startRoutineSession(payload: payload)
        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let sessionPayload = try XCTUnwrap(body["routine_session"] as? [String: Any])
        let itemPayload = try XCTUnwrap((sessionPayload["items"] as? [[String: Any]])?.first)

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/routine_sessions")
        XCTAssertEqual(sessionPayload["id"] as? String, sessionID.uuidString)
        XCTAssertEqual(sessionPayload["routine_id"] as? String, routineID.uuidString)
        XCTAssertEqual(itemPayload["id"] as? String, sessionItemID.uuidString)
        XCTAssertEqual(itemPayload["routine_item_id"] as? String, routineItemID.uuidString.lowercased())
        XCTAssertEqual(startedSession, routineSession)
    }

    func testRoutineAPIClientUpdatesChecklistItem() async throws {
        let itemID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = RoutineAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        var item = routineSessionFixture(itemID: itemID).items[0]
        item.completedAt = "2026-10-07T12:05:00.000Z"
        item.lockVersion = 1
        let payload = RoutineSessionItemUpdatePayload(
            completed: true,
            completedAt: item.completedAt,
            lockVersion: 0
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (
                response,
                try JSONEncoder().encode(["routine_session_item": item])
            )
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let updatedItem = try await apiClient.updateRoutineSessionItem(id: itemID, payload: payload)
        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let itemPayload = try XCTUnwrap(body["routine_session_item"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/routine_session_items/\(itemID.uuidString)")
        XCTAssertEqual(itemPayload["completed"] as? Bool, true)
        XCTAssertEqual(itemPayload["lock_version"] as? Int, 0)
        XCTAssertEqual(updatedItem, item)
    }

    func testRoutineAPIClientCompletesSession() async throws {
        let sessionID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = RoutineAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let routineSession = routineSessionFixture(id: sessionID, status: .completed)
        let payload = RoutineSessionCompletionPayload(
            status: .completed,
            completedAt: "2026-10-07T12:15:00.000Z",
            lockVersion: 0
        )

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (
                response,
                try JSONEncoder().encode(["routine_session": routineSession])
            )
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let completedSession = try await apiClient.completeRoutineSession(
            id: sessionID,
            payload: payload
        )
        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let sessionPayload = try XCTUnwrap(body["routine_session"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/v1/routine_sessions/\(sessionID.uuidString)")
        XCTAssertEqual(sessionPayload["status"] as? String, "completed")
        XCTAssertEqual(sessionPayload["completed_at"] as? String, payload.completedAt)
        XCTAssertEqual(sessionPayload["lock_version"] as? Int, 0)
        XCTAssertEqual(completedSession, routineSession)
    }

    func testRoutineAPIClientListsCompletedSessionHistory() async throws {
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = RoutineAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let routineSession = routineSessionFixture(status: .completed)

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let sessions = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode([routineSession])
            )
            let responseData = try JSONSerialization.data(withJSONObject: [
                "routine_sessions": sessions,
                "meta": ["limit": 25, "offset": 25, "total": 51]
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let page = try await apiClient.listRoutineSessions(
            status: .completed,
            limit: 25,
            offset: 25
        )
        let request = try XCTUnwrap(requestBox.request)
        let queryItems = try XCTUnwrap(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        )

        XCTAssertEqual(request.url?.path, "/api/v1/routine_sessions")
        XCTAssertEqual(
            queryItems,
            [
                URLQueryItem(name: "status", value: "completed"),
                URLQueryItem(name: "limit", value: "25"),
                URLQueryItem(name: "offset", value: "25")
            ]
        )
        XCTAssertEqual(page.sessions, [routineSession])
        XCTAssertEqual(page.nextOffset, 26)
        XCTAssertTrue(page.hasNextPage)
    }

    func testActivityAPIClientListsPaginatedHistory() async throws {
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = ActivityAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let activity = activityFixture()

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let activities = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode([activity])
            )
            let responseData = try JSONSerialization.data(withJSONObject: [
                "activities": activities,
                "meta": ["limit": 25, "offset": 25, "total": 51]
            ])

            return (response, responseData)
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let page = try await apiClient.listActivities(limit: 25, offset: 25)
        let request = try XCTUnwrap(requestBox.request)
        let queryItems = try XCTUnwrap(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        )

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/activities")
        XCTAssertEqual(
            queryItems,
            [
                URLQueryItem(name: "limit", value: "25"),
                URLQueryItem(name: "offset", value: "25"),
                URLQueryItem(name: "include_imports", value: "true")
            ]
        )
        XCTAssertEqual(page.activities, [activity])
        XCTAssertEqual(page.nextOffset, 26)
        XCTAssertTrue(page.hasNextPage)
    }

    func testOuraUploadUsesDedicatedEndpointAndDecodesLinkedActivity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let api = ActivityAPIClient(baseURL: URL(string: "https://fitness.example")!,
                                    session: URLSession(configuration: configuration))
        let game = OuraWorkout(id: UUID(), workoutType: "Basketball", startedAt: "2026-12-28T18:30:00.000Z",
                               endedAt: "2026-12-28T19:30:00.000Z", durationSeconds: 3600, averageBPM: 140)
        let manualID = UUID()
        URLProtocolStub.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/activity_imports")
            let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
            struct Import: Decodable {
                let source: String
                let workout: OuraWorkout
            }
            let body = try JSONDecoder().decode([String: Import].self, from: data)
            XCTAssertEqual(body["activity_import"]?.source, "oura")
            XCTAssertEqual(body["activity_import"]?.workout, game)
            let saved = Activity(id: game.id, kind: .basketball, startedAt: game.startedAt, endedAt: game.endedAt,
                                 notes: "Pickup", focusTags: [], source: .oura, createdAt: "", updatedAt: "",
                                 oura: game, manualActivityID: manualID)
            return (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                    try JSONEncoder().encode(["activity": saved]))
        }
        defer { URLProtocolStub.requestHandler = nil }
        let result = try await api.createActivity(payload: .init(id: game.id, kind: .basketball,
            startedAt: game.startedAt, endedAt: game.endedAt, focusTags: [], oura: game))
        XCTAssertEqual(result.manualActivityID, manualID)
        XCTAssertEqual(result.oura, game)
    }

    func testActivityAPIClientCreatesManualActivity() async throws {
        let activityID = UUID()
        let requestBox = URLRequestBox()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let apiClient = ActivityAPIClient(
            baseURL: URL(string: "https://fitness.example")!,
            session: URLSession(configuration: configuration)
        )
        let payload = ActivityCreatePayload(
            id: activityID,
            kind: .basketball,
            startedAt: "2026-10-08T01:00:00.000Z",
            endedAt: "2026-10-08T02:00:00.000Z",
            notes: "Pickup game",
            focusTags: ["Lower Body", "Cardio"]
        )
        let activity = activityFixture(id: activityID)

        URLProtocolStub.requestHandler = { request in
            requestBox.request = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (
                response,
                try JSONEncoder().encode(["activity": activity])
            )
        }
        defer {
            URLProtocolStub.requestHandler = nil
        }

        let createdActivity = try await apiClient.createActivity(payload: payload)
        let request = try XCTUnwrap(requestBox.request)
        let bodyData = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let activityPayload = try XCTUnwrap(body["activity"] as? [String: Any])

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/activities")
        XCTAssertEqual(activityPayload["id"] as? String, activityID.uuidString)
        XCTAssertEqual(activityPayload["kind"] as? String, "basketball")
        XCTAssertEqual(activityPayload["started_at"] as? String, payload.startedAt)
        XCTAssertEqual(activityPayload["ended_at"] as? String, payload.endedAt)
        XCTAssertEqual(activityPayload["notes"] as? String, "Pickup game")
        XCTAssertEqual(activityPayload["focus_tags"] as? [String], ["Lower Body", "Cardio"])
        XCTAssertEqual(createdActivity, activity)
    }

    @MainActor
    func testOfflineRoutineEditsPreserveEarlierStartsAndReplayInOrder() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let store = RoutineJournalStore(database: database, key: "routine-editor")
        let history = routineSessionFixture(status: .completed)
        try store.save(RoutineJournal(recent: [history]))
        var online = false
        var order: [String] = []
        var remote: RoutineSession?
        let library = LibrarySync(store: .init(database: database), upload: { change in
            guard online else { throw URLError(.notConnectedToInternet) }
            order.append("exercise")
            return change.exercise
        })
        let movement = routineFixture().items[0].exercise
        let added = try library.save(ExerciseFormState(exercise: movement))
        func launch() -> RoutinesViewModel {
            RoutinesViewModel(
                listRoutines: { [] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
                startRoutineSession: { payload in
                    order.append("start")
                    XCTAssertEqual(payload.routineName, "Mobility")
                    XCTAssertEqual(payload.items.count, 1)
                    XCTAssertEqual(payload.items[0].targetReps, 8)
                    XCTAssertEqual(payload.items[0].loadType, .lb)
                    var session = try XCTUnwrap(remote)
                    session.items[0].routineItemID = nil
                    return session
                },
                updateRoutineSessionItem: { id, payload in
                    order.append("result")
                    var item = try XCTUnwrap(remote?.items.first)
                    XCTAssertEqual(item.id, id)
                    XCTAssertEqual(payload.setResults?["1"]?.value, 0)
                    XCTAssertEqual(payload.setResults?["1"]?.load, 15)
                    item.setResults = payload.setResults
                    item.completedAt = payload.completedAt
                    item.lockVersion += 1
                    return item
                },
                completeRoutineSession: { _, payload in
                    order.append("finish")
                    var session = try XCTUnwrap(remote)
                    session.status = .completed
                    session.completedAt = payload.completedAt
                    return session
                }, routineSessionStartStore: routineSessionStartStore(), store: store, library: library,
                saveRoutine: { routine, creating in
                    guard online else { throw URLError(.notConnectedToInternet) }
                    order.append("routine")
                    XCTAssertTrue(creating)
                    XCTAssertEqual(routine.items.map(\.exerciseID), [added.id])
                    return routine
                })
        }
        var routine = routineFixture()
        routine.name = "Mobility"
        routine.items[0].exercise.loadType = .lb
        routine.items[0].sets = 1
        let model = launch()
        let createError = await model.save(routine, editing: nil)
        XCTAssertNil(createError)
        model.togglePin(routine)
        let started = try XCTUnwrap(model.start(routine: routine))
        remote = started
        XCTAssertTrue(model.record(0, load: 15, unit: .lb, set: 1, itemID: started.items[0].id, in: started.id))
        let logged = model.activeSessions
        var edited = routine
        edited.name = "Morning"
        edited.items.removeAll()
        edited.add(added)
        edited.items[0].changeMode(to: .duration)
        edited.items[0].targetDurationSeconds = 30
        edited.items[0].notesOverride = "  Each side  "
        let editError = await model.save(edited, editing: routine)
        XCTAssertNil(editError)
        XCTAssertEqual(model.activeSessions, logged)
        XCTAssertTrue(model.complete(sessionID: started.id))
        await model.load()
        await model.sync()
        let saved = try store.load()
        XCTAssertTrue(saved.hasPending)
        let reopened = launch()
        XCTAssertEqual(reopened.pinned?.name, "Morning")
        XCTAssertEqual(reopened.pinned?.items.first?.position, 1)
        XCTAssertEqual(reopened.pinned?.items.first?.notesOverride, "Each side")
        XCTAssertEqual(reopened.pinned?.items.first?.targetDurationSeconds, 30)
        XCTAssertEqual(reopened.recent.first?.routineName, "Mobility")
        XCTAssertEqual(reopened.recent.last, history)
        online = true
        await reopened.sync()
        XCTAssertEqual(order, ["exercise", "routine", "start", "result", "finish"])
        XCTAssertFalse(try store.load().hasPending)
        XCTAssertEqual(try store.load().recent, saved.recent)
    }

    @MainActor
    func testRoutineConflictAndStaleSheetPreserveBothVersions() async throws {
        let routine = routineFixture()
        let history = routineSessionFixture(routineID: routine.id, status: .completed)
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "edit")
        try store.save(RoutineJournal(library: [routine], recent: [history]))
        var mac = routine
        mac.lockVersion += 1
        mac.items[0].sets = 4
        let model = RoutinesViewModel(
            listRoutines: { [mac] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(), store: store,
            saveRoutine: { plan, creating in
                XCTAssertFalse(creating)
                return plan.lockVersion == mac.lockVersion ? plan : mac
            })
        var edited = routine
        edited.add(routineFixture().items[0].exercise)
        edited.items.swapAt(0, 1)
        let error = await model.save(edited, editing: routine)
        XCTAssertNil(error)
        await model.sync()
        XCTAssertEqual(model.conflict(routine.id), mac)
        XCTAssertEqual(model.routines[0].items.map(\.id), edited.items.map(\.id))
        XCTAssertEqual(model.routines[0].items.map(\.position), [1, 2])
        model.resolveConflict(routine.id, keepLocal: true)
        await model.sync()
        XCTAssertFalse(model.hasPending)
        XCTAssertEqual(model.routines[0].lockVersion, mac.lockVersion)
        let stale = await model.save(routine, editing: routine)
        XCTAssertNotNil(stale)
        XCTAssertEqual(try store.load().recent, [history])
    }

    @MainActor
    func testRoutineSaveResponseDoesNotDiscardANewerEdit() async throws {
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "in-flight")
        let routine = routineFixture()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var sent: [Routine] = []
        let model = RoutinesViewModel(
            listRoutines: { [] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(), store: store,
            saveRoutine: { plan, creating in
                sent.append(plan)
                if creating {
                    for await _ in gate.stream { break }
                }
                var accepted = plan
                accepted.lockVersion += 1
                return accepted
            })
        let first = await model.save(routine, editing: nil)
        XCTAssertNil(first)
        for _ in 0..<100 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        var edited = routine
        edited.items[0].changeMode(to: .duration)
        edited.items[0].targetDurationSeconds = 45
        let second = await model.save(edited, editing: routine)
        XCTAssertNil(second)
        gate.continuation.finish()
        await model.sync()
        XCTAssertEqual(sent.map(\.lockVersion), [0, 1])
        XCTAssertNil(sent.last?.items.first?.targetReps)
        XCTAssertEqual(try store.load().library.first?.items.first?.targetDurationSeconds, 45)
        XCTAssertFalse(model.hasPending)
    }

    func testRoutineClientRecoversLostCreateWithoutDuplicatingItems() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        let client = RoutineAPIClient(baseURL: URL(string: "https://fitness.example")!,
                                      session: URLSession(configuration: configuration))
        let routine = routineFixture()
        let box = URLRequestBox()
        URLProtocolStub.requestHandler = { request in
            if request.httpMethod == "POST" {
                box.request = request
                return (HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!, Data())
            }
            XCTAssertEqual(request.url?.path, "/api/v1/routines/\(routine.id.uuidString)")
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONEncoder().encode(["routine": routine]))
        }
        defer { URLProtocolStub.requestHandler = nil }
        let reply = try await client.save(routine, creating: true)
        XCTAssertEqual(reply, routine)
        let request = try XCTUnwrap(box.request)
        XCTAssertEqual(request.url?.path, "/api/v1/routines/offline")
        let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream?.readData())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["client_id"] as? String, routine.id.uuidString)
        let plan = try XCTUnwrap(body["routine"] as? [String: Any])
        XCTAssertNil(plan["lock_version"])
        let row = try XCTUnwrap((plan["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["id"] as? String, routine.items[0].id.uuidString)
        XCTAssertEqual(row["target_reps"] as? Int, 8)
    }

    @MainActor
    func testRenameUpdatesPinnedRoutineWithoutReplacingItemsOrHistory() async throws {
        let routine = routineFixture()
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "rename")
        var session = routineSessionFixture(routineID: routine.id, status: .completed)
        session.completedAt = Date().apiTimestamp
        try store.save(RoutineJournal(library: [routine], pin: routine.id, recent: [session]))
        let model = RoutinesViewModel(
            listRoutines: { [routine] },
            listActiveSessions: { throw RoutineAPIError.invalidResponse },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: .live, store: store,
            renameRoutine: { source, name in
                if name == "Offline" { throw URLError(.notConnectedToInternet) }
                if name == "Conflict" { throw RoutineAPIError.requestFailed(statusCode: 409) }
                var updated = source
                updated.name = name
                updated.lockVersion += 1
                return updated
            }
        )
        let blank = await model.rename(routine, to: "  ")
        XCTAssertNotNil(blank)
        let offline = await model.rename(routine, to: "Offline")
        XCTAssertNil(offline)
        await model.load()
        await model.sync()
        let journal = try store.load()
        XCTAssertTrue(model.hasPending)
        XCTAssertEqual(journal.library.first?.name, "Offline")
        XCTAssertEqual(model.displayName(for: session), "Offline")
        let unrelated = routineSessionFixture()
        XCTAssertEqual(model.displayName(for: unrelated), unrelated.routineName)
        XCTAssertTrue(model.completedToday(routine))
        XCTAssertEqual(HomeWidgetPlan.routine(journal).completedToday, true)
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        XCTAssertEqual(HomeWidgetPlan.routine(journal, now: tomorrow).completedToday, false)
        let conflict = await model.rename(try XCTUnwrap(model.pinned), to: "Conflict")
        XCTAssertNil(conflict)
        await model.sync()
        XCTAssertEqual(model.conflictedRoutines.first?.name, "Conflict")
        model.resolveConflict(routine.id, keepLocal: false)
        XCTAssertEqual(model.pinned, routine)
        let result = await model.rename(routine, to: "  Mobility  ")
        XCTAssertNil(result)
        await model.sync()
        XCTAssertFalse(model.hasPending)
        XCTAssertEqual(model.pinned?.name, "Mobility")
        XCTAssertEqual(model.displayName(for: session), "Mobility")
        XCTAssertEqual(try store.load().library.first?.items, routine.items)
        XCTAssertEqual(try store.load().recent, [session])
    }

    func testLegacyRoutineChecksDecodeWithoutInventingSetResults() throws {
        let id = UUID()
        let payload = #"{"check":{"_0":"\#(id.uuidString)","completedAt":"2026-12-27T10:00:00.000Z"}}"#
        let change = try JSONDecoder().decode(RoutineJournal.Change.self, from: Data(payload.utf8))
        guard case .check(let itemID, let time, let results) = change else {
            return XCTFail("Expected legacy checklist entry")
        }
        XCTAssertEqual(itemID, id)
        XCTAssertNotNil(time)
        XCTAssertNil(results)
        let legacy = routineSessionFixture(status: .completed)
        XCTAssertFalse(legacy.items[0].usesSets)
        XCTAssertNil(legacy.items[0].setResults)
    }

    @MainActor
    func testReviewingTodaysFinishDoesNotCreateARepeat() throws {
        let routine = routineFixture()
        var session = routineSessionFixture(routineID: routine.id, status: .completed)
        session.completedAt = Date().apiTimestamp
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "review")
        try store.save(RoutineJournal(library: [routine], pin: routine.id, recent: [session]))
        let model = RoutinesViewModel(
            listRoutines: { [routine] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in throw URLError(.notConnectedToInternet) },
            updateRoutineSessionItem: { _, _ in throw URLError(.notConnectedToInternet) },
            completeRoutineSession: { _, _ in throw URLError(.notConnectedToInternet) },
            routineSessionStartStore: routineSessionStartStore(), store: store
        )
        let host = UIHostingController(rootView: DailySheet(viewModel: model, route: DailyRoute(routine: routine)))
        XCTAssertGreaterThan(host.sizeThatFits(in: CGSize(width: 375, height: 667)).height, 0)
        XCTAssertEqual(model.latestToday(routine), session)
        XCTAssertTrue(try store.load().sessions.isEmpty)
        XCTAssertFalse(model.hasPending)
    }

    func testOldUntouchedStartsDoNotOverrideTodayOrEraseProgress() {
        let routine = routineFixture()
        var old = routineSessionFixture(routineID: routine.id)
        old.startedAt = Date().addingTimeInterval(-172800).apiTimestamp
        var journal = RoutineJournal(library: [routine], pin: routine.id, sessions: [old])
        XCTAssertNil(HomeWidgetPlan.routine(journal).sessionID)
        XCTAssertEqual(journal.sessions, [old])
        let fresh = routineSessionFixture(routineID: routine.id)
        journal.sessions.append(fresh)
        XCTAssertEqual(journal.resumable(on: .now), [fresh])
        journal.sessions[0].items[0].completedAt = old.startedAt
        XCTAssertEqual(HomeWidgetPlan.routine(journal).sessionID, old.id)
    }

    @MainActor
    func testRoutinesShowActiveSessionWhileAvailableListIsStillLoading() async throws {
        let routine = routineFixture()
        let active = routineSessionFixture(routineID: routine.id)
        let gate = AsyncStream<Void>.makeStream()
        let model = RoutinesViewModel(
            listRoutines: {
                for await _ in gate.stream { break }
                return [routine]
            },
            listActiveSessions: { RoutineSessionPage(sessions: [active], limit: 50, offset: 0, total: 1) },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore()
        )
        let refresh = Task { await model.load() }
        defer { gate.continuation.finish() }
        for _ in 0..<100 where model.activeSessions.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.activeSessions, [active])
        XCTAssertTrue(model.routines.isEmpty)
        XCTAssertTrue(model.isLoading)
        gate.continuation.finish()
        await refresh.value
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.routines, [routine])
    }

    @MainActor
    func testRoutineRefreshKeepsPreviousResultsOnFailureAndRecoversOnRetry() async {
        let routine = routineFixture()
        let session = routineSessionFixture(routineID: routine.id)
        var fail = false
        let model = RoutinesViewModel(
            listRoutines: {
                if fail { throw URLError(.timedOut) }
                return [routine]
            },
            listActiveSessions: {
                RoutineSessionPage(sessions: fail ? [session] : [], limit: 50, offset: 0, total: 1)
            },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore()
        )
        await model.load()
        fail = true
        await model.load()
        XCTAssertNotNil(model.loadError)
        XCTAssertEqual(model.routines, [routine])
        XCTAssertEqual(model.activeSessions, [session])
        fail = false
        await model.load()
        XCTAssertNil(model.loadError)
        XCTAssertTrue(model.activeSessions.isEmpty)
    }

    @MainActor
    func testLateRoutineResponseCannotRemoveNewlyStartedSession() async throws {
        let routine = routineFixture()
        let session = routineSessionFixture(routineID: routine.id)
        let gate = AsyncStream<Void>.makeStream()
        var readingSessions = false
        let model = RoutinesViewModel(
            listRoutines: { [routine] },
            listActiveSessions: {
                readingSessions = true
                for await _ in gate.stream { break }
                return RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0)
            },
            startRoutineSession: { _ in session },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore()
        )
        let refresh = Task { await model.load() }
        defer { gate.continuation.finish() }
        for _ in 0..<100 where !readingSessions || model.routines.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(readingSessions)
        XCTAssertEqual(model.routines, [routine])
        let local = model.start(routine: routine)
        gate.continuation.finish()
        await refresh.value
        XCTAssertEqual(model.activeSessions.first, local)
    }

    @MainActor
    func testRoutinesLoadAvailableAndActiveSessions() async {
        let routine = routineFixture()
        let activeSession = routineSessionFixture(routineID: routine.id)
        let viewModel = RoutinesViewModel(
            listRoutines: { [routine] },
            listActiveSessions: {
                RoutineSessionPage(
                    sessions: [activeSession],
                    limit: 50,
                    offset: 0,
                    total: 1
                )
            },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore()
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.routines, [routine])
        XCTAssertEqual(viewModel.activeSessions, [activeSession])
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testRoutinesStartBuildsStableSessionSnapshotIdentifiers() async throws {
        let routineID = UUID()
        let routineItemID = UUID()
        let routine = routineFixture(id: routineID, itemID: routineItemID)
        let sessionID = UUID()
        let sessionItemID = UUID()
        var identifiers = [sessionID, sessionItemID]
        var capturedPayload: RoutineSessionStartPayload?
        let startStoreBox = RoutineSessionStartStoreBox()
        let viewModel = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: {
                RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0)
            },
            startRoutineSession: { payload in
                capturedPayload = payload
                return self.routineSessionFixture(
                    id: payload.id,
                    routineID: payload.routineID,
                    itemID: payload.items[0].id,
                    routineItemID: payload.items[0].routineItemID,
                    exerciseID: routine.items[0].exerciseID
                )
            },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(box: startStoreBox),
            now: { Date(timeIntervalSince1970: 0) },
            makeID: { identifiers.removeFirst() }
        )

        let session = viewModel.start(routine: routine)
        await viewModel.sync()
        let payload = try XCTUnwrap(capturedPayload)

        XCTAssertEqual(payload.id, sessionID)
        XCTAssertEqual(payload.routineID, routineID)
        XCTAssertEqual(payload.startedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(payload.items[0].id, sessionItemID)
        XCTAssertEqual(payload.items[0].routineItemID, routineItemID)
        XCTAssertEqual(session?.id, sessionID)
        XCTAssertEqual(viewModel.activeSessions.map(\.id), [sessionID])
        XCTAssertNil(startStoreBox.payload)
    }

    @MainActor
    func testRoutinesRetryPendingStartWithSameIdentifiers() async throws {
        let routine = routineFixture()
        let sessionID = UUID()
        let sessionItemID = UUID()
        var identifiers = [sessionID, sessionItemID]
        var submittedPayloads: [RoutineSessionStartPayload] = []
        let startStoreBox = RoutineSessionStartStoreBox()
        let viewModel = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: {
                RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0)
            },
            startRoutineSession: { payload in
                submittedPayloads.append(payload)
                if submittedPayloads.count == 1 {
                    throw RoutineAPIError.requestFailed(statusCode: 500)
                }

                return self.routineSessionFixture(
                    id: payload.id,
                    routineID: payload.routineID,
                    itemID: payload.items[0].id,
                    routineItemID: payload.items[0].routineItemID,
                    exerciseID: routine.items[0].exerciseID
                )
            },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(box: startStoreBox),
            now: { Date(timeIntervalSince1970: 0) },
            makeID: { identifiers.removeFirst() }
        )

        let firstSession = try XCTUnwrap(viewModel.start(routine: routine))
        await viewModel.sync()
        XCTAssertTrue(viewModel.hasPending)
        let retriedSession = viewModel.start(routine: routine)
        await viewModel.sync()

        XCTAssertEqual(firstSession.id, sessionID)
        XCTAssertEqual(submittedPayloads.count, 2)
        XCTAssertEqual(submittedPayloads.first, submittedPayloads.last)
        XCTAssertEqual(retriedSession?.id, sessionID)
        XCTAssertFalse(viewModel.hasPending)
    }

    @MainActor
    func testRoutinesKeepRejectedStartWithoutBlockingAnotherRoutine() async throws {
        let rejectedRoutine = routineFixture()
        let nextRoutine = routineFixture()
        let rejectedSessionID = UUID()
        let rejectedItemID = UUID()
        let nextSessionID = UUID()
        let nextItemID = UUID()
        var identifiers = [rejectedSessionID, rejectedItemID, nextSessionID, nextItemID]
        var submittedPayloads: [RoutineSessionStartPayload] = []
        let startStoreBox = RoutineSessionStartStoreBox()
        let viewModel = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: {
                RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0)
            },
            startRoutineSession: { payload in
                submittedPayloads.append(payload)
                if payload.routineID == rejectedRoutine.id {
                    throw RoutineAPIError.requestFailed(statusCode: 422)
                }

                return self.routineSessionFixture(
                    id: payload.id,
                    routineID: payload.routineID,
                    itemID: payload.items[0].id,
                    routineItemID: payload.items[0].routineItemID,
                    exerciseID: nextRoutine.items[0].exerciseID
                )
            },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(box: startStoreBox),
            now: { Date(timeIntervalSince1970: 0) },
            makeID: { identifiers.removeFirst() }
        )

        let rejected = try XCTUnwrap(viewModel.start(routine: rejectedRoutine))
        let next = try XCTUnwrap(viewModel.start(routine: nextRoutine))
        await viewModel.sync()

        XCTAssertEqual(submittedPayloads.map(\.id), [rejectedSessionID, nextSessionID])
        XCTAssertTrue(viewModel.isPending(rejected.id))
        XCTAssertFalse(viewModel.isPending(next.id))
        XCTAssertTrue(viewModel.needsAttention)
    }

    @MainActor
    func testRoutineSharesWorkoutEntryHistoryAndKeepsSecondsSeparate() throws {
        var routine = routineFixture()
        routine.items[0].exercise.loadType = .lb
        let id = routine.items[0].exerciseID
        var previous = routineSessionFixture(routineID: routine.id, exerciseID: id, status: .completed)
        let next = routineSessionFixture(routineID: routine.id, exerciseID: id).workout(in: [routine])
        let exercise = try XCTUnwrap(next.exercises.first)
        XCTAssertEqual(exercise.selectedExerciseID, id)
        XCTAssertEqual(exercise.workoutSessionSets.count, 3)
        let legacy = RecentWorkouts().including([previous], timed: false)
        XCTAssertNil(SetEntry.next(in: next, history: legacy)?.weight)
        previous.items[0].setResults = ["1": .init(value: 8, load: 17.5, unit: .lb)]
        let history = RecentWorkouts().including([previous], timed: false)
        XCTAssertEqual(SetEntry.next(in: next, history: history)?.weight, 17.5)
        XCTAssertTrue(RecentWorkouts().including([previous], timed: true).sessions.isEmpty)
        routine.items[0].exercise.loadType = .kg
        let changed = routineSessionFixture(routineID: routine.id, exerciseID: id).workout(in: [routine])
        XCTAssertNil(SetEntry.next(in: changed, history: history)?.weight)
    }

    @MainActor
    func testRoutineSkippingPreservesFailedAttemptAndLoad() throws {
        let session = routineSessionFixture()
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "skip")
        try store.save(RoutineJournal(sessions: [session]))
        let model = RoutinesViewModel(
            listRoutines: { [] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in throw URLError(.notConnectedToInternet) },
            updateRoutineSessionItem: { _, _ in throw URLError(.notConnectedToInternet) },
            completeRoutineSession: { _, _ in throw URLError(.notConnectedToInternet) },
            routineSessionStartStore: routineSessionStartStore(), store: store
        )
        XCTAssertTrue(model.record(0, load: 25, unit: .lb, set: 1, itemID: session.items[0].id, in: session.id))
        model.skipRemaining(session.workout(in: []).exercises[0], in: session.id)
        XCTAssertTrue(model.complete(sessionID: session.id))
        let rows = try XCTUnwrap(store.load().recent.first).workout(in: []).exercises[0].workoutSessionSets
        XCTAssertEqual(rows.map(\.completionState), [.attemptedButTargetNotMet, .notPerformed, .notPerformed])
        XCTAssertEqual(rows.first?.actualLoadValue, 25)
    }

    @MainActor
    func testOfflineSetResultsSurviveRelaunchAndReplayInOrder() async throws {
        let routine = routineFixture()
        var session = routineSessionFixture(routineID: routine.id)
        let item = session.items[0]
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "sets")
        try store.save(RoutineJournal(library: [routine], pin: routine.id, sessions: [session]))
        var online = false
        func launch() -> RoutinesViewModel {
            RoutinesViewModel(
                listRoutines: { [routine] }, listActiveSessions: { throw URLError(.notConnectedToInternet) },
                startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
                updateRoutineSessionItem: { _, payload in
                    guard online else { throw URLError(.notConnectedToInternet) }
                    XCTAssertEqual(payload.lockVersion, session.items[0].lockVersion)
                    session.items[0].lockVersion += 1
                    session.items[0].completedAt = payload.completedAt
                    session.items[0].setResults = payload.setResults
                    return session.items[0]
                },
                completeRoutineSession: { _, _ in throw URLError(.notConnectedToInternet) },
                routineSessionStartStore: routineSessionStartStore(), store: store
            )
        }
        let model = launch()
        XCTAssertFalse(model.record(-1, set: 1, itemID: item.id, in: session.id))
        XCTAssertTrue(model.record(0, unit: .lb, set: 1, itemID: item.id, in: session.id))
        XCTAssertTrue(model.record(8, unit: .lb, set: 3, itemID: item.id, in: session.id))
        await model.sync()
        XCTAssertEqual(HomeWidgetPlan.routine(try store.load()).detail, "2 of 3 sets")
        let reopened = launch()
        XCTAssertFalse(reopened.complete(sessionID: session.id))
        XCTAssertTrue(reopened.record(nil, unit: .lb, set: 3, itemID: item.id, in: session.id))
        XCTAssertTrue(reopened.record(7, load: 12.5, unit: .lb, set: 2, itemID: item.id, in: session.id))
        XCTAssertTrue(reopened.record(6, unit: .lb, set: 3, itemID: item.id, in: session.id))
        online = true
        await reopened.sync()
        XCTAssertEqual(session.items[0].setResults?.compactMapValues(\.value), ["1": 0, "2": 7, "3": 6])
        XCTAssertEqual(session.items[0].setResults?["2"]?.load, 12.5)
        XCTAssertTrue(session.items[0].isCompleted)
        XCTAssertTrue(reopened.complete(sessionID: session.id))
        XCTAssertEqual(try store.load().recent.first?.items.first?.setResults, session.items[0].setResults)
    }

    @MainActor
    func testOfflineRoutinePinResumeUndoFinishAndReplayAcrossLaunches() async throws {
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "test")
        let routine = routineFixture()
        let other = routineFixture()
        var online = false
        var remote: RoutineSession?
        var checks: [Bool] = []
        var starts: [UUID] = []
        func launch() -> RoutinesViewModel {
            RoutinesViewModel(
                listRoutines: { [routine, other] },
                listActiveSessions: { RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0) },
                startRoutineSession: { payload in
                    guard online else { throw URLError(.notConnectedToInternet) }
                    starts.append(payload.id)
                    remote = self.routineSessionFixture(id: payload.id, routineID: routine.id,
                        itemID: payload.items[0].id, routineItemID: payload.items[0].routineItemID,
                        exerciseID: routine.items[0].exerciseID)
                    return try XCTUnwrap(remote)
                },
                updateRoutineSessionItem: { id, payload in
                    XCTAssertEqual(id, remote?.items[0].id)
                    XCTAssertEqual(payload.lockVersion, remote?.items[0].lockVersion)
                    remote?.items[0].completedAt = payload.completedAt
                    remote?.items[0].lockVersion += 1
                    checks.append(payload.completed)
                    return try XCTUnwrap(remote?.items[0])
                },
                completeRoutineSession: { id, payload in
                    XCTAssertEqual(id, remote?.id)
                    XCTAssertEqual(remote?.items[0].isCompleted, true)
                    remote?.completedAt = payload.completedAt
                    remote?.status = .completed
                    return try XCTUnwrap(remote)
                },
                routineSessionStartStore: routineSessionStartStore(), store: store
            )
        }
        let first = launch()
        await first.load()
        first.togglePin(other)
        first.togglePin(routine)
        let session = try XCTUnwrap(first.start(routine: routine))
        let row = try XCTUnwrap(session.items.first)
        XCTAssertEqual(row.notes, routine.items[0].notesOverride)
        XCTAssertFalse(first.complete(sessionID: session.id))
        first.toggle(itemID: row.id, in: session.id)
        await first.sync()

        let reopened = launch()
        XCTAssertEqual(reopened.pinned, routine)
        XCTAssertEqual(reopened.start(routine: routine)?.id, session.id)
        XCTAssertEqual(reopened.activeSessions.first?.items.first?.isCompleted, true)
        reopened.toggle(itemID: row.id, in: session.id)
        XCTAssertFalse(reopened.complete(sessionID: session.id))
        reopened.toggle(itemID: row.id, in: session.id)
        XCTAssertTrue(reopened.complete(sessionID: session.id))
        let another = try XCTUnwrap(reopened.start(routine: routine))
        XCTAssertNotEqual(another.id, session.id)
        await reopened.sync()
        reopened.togglePin(routine)

        let retry = launch()
        XCTAssertNil(retry.pinned)
        XCTAssertEqual(retry.recent.map(\.id), [session.id])
        XCTAssertEqual(retry.activeSessions.map(\.id), [another.id])
        online = true
        await retry.sync()
        XCTAssertEqual(starts, [session.id, another.id])
        XCTAssertEqual(checks, [true, false, true])
        XCTAssertFalse(launch().hasPending)
        XCTAssertEqual(launch().activeSessions.map(\.id), [another.id])
    }

    @MainActor
    func testFinishedOfflineChecklistReplaysOnlyOntoUntouchedMatchingExercises() async throws {
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "test")
        let routineID = UUID()
        var remote = routineSessionFixture(routineID: routineID)
        var second = routineSessionFixture().items[0]
        second.position = 2
        remote.items.append(second)
        var local = remote
        local.status = .completed
        local.completedAt = "2026-10-07T12:15:00.000Z"
        local.startedAt = "2026-10-07T12:00:00.000Z"
        remote.startedAt = local.startedAt
        for i in local.items.indices {
            local.items[i].targetMode = .completionOnly
            local.items[i].sets = nil
            local.items[i].targetReps = nil
            local.items[i].completedAt = "2026-10-07T12:0\(i):30.000Z"
        }
        let start = RoutineSessionStartPayload(id: local.id, routineID: routineID, startedAt: local.startedAt,
            items: try local.items.map { RoutineSessionItemStartPayload(id: $0.id, routineItemID: try XCTUnwrap($0.routineItemID)) })
        let changes: [RoutineJournal.Change] = [.start(start)] + local.items.map {
            .check($0.id, completedAt: $0.completedAt)
        } + [.finish(try XCTUnwrap(local.completedAt))]
        let result = RoutineSetResult(value: 6, load: 10, unit: .kg)
        var history = routineSessionFixture(status: .completed)
        history.items[0].setResults = ["1": result]
        try store.save(RoutineJournal(sessions: [local], pending: [local.id: changes], recent: [local, history]))

        var writes: [UUID] = []
        let model = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: { RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0) },
            startRoutineSession: { payload in
                XCTAssertEqual(payload, start)
                return remote
            },
            updateRoutineSessionItem: { id, payload in
                let i = try XCTUnwrap(remote.items.firstIndex { $0.id == id })
                XCTAssertEqual(payload.completedAt, local.items[i].completedAt)
                XCTAssertNil(payload.setResults)
                writes.append(id)
                remote.items[i].completedAt = payload.completedAt
                remote.items[i].lockVersion += 1
                return remote.items[i]
            },
            completeRoutineSession: { id, payload in
                XCTAssertEqual(id, local.id)
                XCTAssertEqual(payload.completedAt, local.completedAt)
                remote.status = .completed
                remote.completedAt = payload.completedAt
                return remote
            },
            routineSessionStartStore: routineSessionStartStore(), store: store
        )

        remote.items[1].exerciseID = UUID()
        await model.sync()
        XCTAssertTrue(model.needsAttention)
        remote.items[1] = second
        remote.items[1].setResults = ["1": result]
        await model.sync()
        XCTAssertTrue(model.needsAttention)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(try store.load().pending[local.id]?.count, changes.count)

        remote.items[1] = second
        await model.sync()
        await model.sync()
        XCTAssertFalse(model.hasPending)
        XCTAssertFalse(model.needsAttention)
        XCTAssertEqual(writes, local.items.map(\.id))
        XCTAssertEqual(remote.status, .completed)
        XCTAssertEqual(try store.load().recent, [local, history])
    }

    @MainActor
    func testRoutineKeepsLocalChecksIfTheExerciseWasReplacedOnTheMac() async throws {
        let routine = routineFixture()
        let model = RoutinesViewModel(
            listRoutines: { [routine] },
            listActiveSessions: { RoutineSessionPage(sessions: [], limit: 50, offset: 0, total: 0) },
            startRoutineSession: { payload in
                self.routineSessionFixture(id: payload.id, routineID: routine.id,
                    itemID: payload.items[0].id, routineItemID: payload.items[0].routineItemID,
                    exerciseID: UUID())
            },
            updateRoutineSessionItem: { _, _ in
                XCTFail("A different exercise cannot receive the checkmark")
                throw RoutineAPIError.invalidResponse
            },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore()
        )
        let session = try XCTUnwrap(model.start(routine: routine))
        model.toggle(itemID: session.items[0].id, in: session.id)
        await model.sync()
        XCTAssertTrue(model.needsAttention)
        XCTAssertTrue(model.isPending(session.id))
        XCTAssertEqual(model.active(for: routine)?.items.first?.isCompleted, true)
    }

    @MainActor
    func testRoutineReconcilesLostCheckAndFinishRepliesWithoutOverwritingHistory() async throws {
        let session = routineSessionFixture()
        var server = session
        var checks = 0
        var finishes = 0
        let model = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: { RoutineSessionPage(sessions: [session], limit: 50, offset: 0, total: 1) },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, payload in
                checks += 1
                if checks == 1 {
                    server.items[0].completedAt = payload.completedAt
                    server.items[0].lockVersion += 1
                    throw URLError(.timedOut)
                }
                throw RoutineAPIError.requestFailed(statusCode: 409)
            },
            completeRoutineSession: { _, payload in
                finishes += 1
                if finishes == 1 {
                    server.status = .completed
                    server.completedAt = payload.completedAt
                    throw URLError(.timedOut)
                }
                throw RoutineAPIError.requestFailed(statusCode: 422)
            },
            routineSessionStartStore: routineSessionStartStore(),
            fetchSession: { _ in server }
        )
        await model.load()
        model.toggle(itemID: session.items[0].id, in: session.id)
        XCTAssertTrue(model.complete(sessionID: session.id))
        await model.sync()
        XCTAssertTrue(model.hasPending)
        await model.sync()
        XCTAssertTrue(model.hasPending)
        await model.sync()
        XCTAssertFalse(model.hasPending)
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(finishes, 2)
        XCTAssertEqual(model.recent.map(\.id), [session.id])
    }

    @MainActor
    func testRoutinesLoadClearsReconciledPendingStart() async {
        let routine = routineFixture()
        let activeSession = routineSessionFixture(routineID: routine.id)
        let pendingPayload = RoutineSessionStartPayload(
            id: activeSession.id,
            routineID: routine.id,
            startedAt: activeSession.startedAt,
            items: activeSession.items.compactMap { item in
                item.routineItemID.map {
                    RoutineSessionItemStartPayload(id: item.id, routineItemID: $0)
                }
            }
        )
        let startStoreBox = RoutineSessionStartStoreBox(payload: pendingPayload)
        let viewModel = RoutinesViewModel(
            listRoutines: { [routine] },
            listActiveSessions: {
                RoutineSessionPage(
                    sessions: [activeSession],
                    limit: 50,
                    offset: 0,
                    total: 1
                )
            },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(box: startStoreBox)
        )

        await viewModel.load()

        XCTAssertNil(startStoreBox.payload)
        XCTAssertEqual(viewModel.activeSessions, [activeSession])
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testRoutinesToggleMergesServerChecklistItem() async throws {
        let activeSession = routineSessionFixture()
        let item = try XCTUnwrap(activeSession.items.first)
        var capturedPayload: RoutineSessionItemUpdatePayload?
        var completedItem = item
        completedItem.completedAt = "2026-10-07T12:05:00.000Z"
        completedItem.lockVersion = 1
        let viewModel = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: {
                RoutineSessionPage(
                    sessions: [activeSession],
                    limit: 50,
                    offset: 0,
                    total: 1
                )
            },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { id, payload in
                XCTAssertEqual(id, item.id)
                capturedPayload = payload
                return completedItem
            },
            completeRoutineSession: { _, _ in throw RoutineAPIError.invalidResponse },
            routineSessionStartStore: routineSessionStartStore(),
            now: { Date(timeIntervalSince1970: 0) }
        )
        await viewModel.load()

        viewModel.toggle(itemID: item.id, in: activeSession.id)
        await viewModel.sync()
        let payload = try XCTUnwrap(capturedPayload)

        XCTAssertTrue(payload.completed)
        XCTAssertEqual(payload.completedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(payload.lockVersion, 0)
        XCTAssertEqual(viewModel.activeSessions[0].items[0], completedItem)
        XCTAssertFalse(viewModel.hasPending)
    }

    @MainActor
    func testRoutinesCompleteCheckedSessionAndRemoveItFromActiveList() async throws {
        var activeSession = routineSessionFixture()
        activeSession.items[0].completedAt = "2026-10-07T12:05:00.000Z"
        activeSession.items[0].lockVersion = 1
        var completedSession = activeSession
        completedSession.status = .completed
        completedSession.completedAt = "2026-10-07T12:15:00.000Z"
        completedSession.lockVersion = 1
        var capturedPayload: RoutineSessionCompletionPayload?
        let viewModel = RoutinesViewModel(
            listRoutines: { [] },
            listActiveSessions: {
                RoutineSessionPage(
                    sessions: [activeSession],
                    limit: 50,
                    offset: 0,
                    total: 1
                )
            },
            startRoutineSession: { _ in throw RoutineAPIError.invalidResponse },
            updateRoutineSessionItem: { _, _ in throw RoutineAPIError.invalidResponse },
            completeRoutineSession: { id, payload in
                XCTAssertEqual(id, activeSession.id)
                capturedPayload = payload
                return completedSession
            },
            routineSessionStartStore: routineSessionStartStore(),
            now: { Date(timeIntervalSince1970: 0) }
        )
        await viewModel.load()

        let didComplete = viewModel.complete(sessionID: activeSession.id)
        await viewModel.sync()
        let payload = try XCTUnwrap(capturedPayload)

        XCTAssertTrue(didComplete)
        XCTAssertEqual(payload.status, .completed)
        XCTAssertEqual(payload.completedAt, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(payload.lockVersion, activeSession.lockVersion)
        XCTAssertTrue(viewModel.activeSessions.isEmpty)
    }

    @MainActor
    func testRoutineHistoryLoadsSubsequentPagesWithoutDuplicates() async {
        let firstSession = routineSessionFixture(status: .completed)
        let secondSession = routineSessionFixture(status: .completed)
        var offsets: [Int] = []
        let viewModel = RoutineHistoryViewModel { offset in
            offsets.append(offset)
            if offset == 0 {
                return RoutineSessionPage(
                    sessions: [firstSession],
                    limit: 1,
                    offset: 0,
                    total: 2
                )
            }

            return RoutineSessionPage(
                sessions: [firstSession, secondSession],
                limit: 1,
                offset: 1,
                total: 2
            )
        }

        await viewModel.load()
        await viewModel.loadMore()

        XCTAssertEqual(offsets, [0, 1])
        XCTAssertEqual(viewModel.sessions, [firstSession, secondSession])
        XCTAssertFalse(viewModel.canLoadMore)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testOuraStrengthSupplementsCompletedSetsAndLeavesUnmatchedWorkoutsVisible() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let journal = ActivityJournal(database: database, scope: "owner") { _ in throw URLError(.notConnectedToInternet) }
        let start = Date()
        let end = start.addingTimeInterval(3600)
        let draft = try WorkoutSessionDraft(template: offlineWorkoutTemplateFixture(), startedAt: start)
        var session = draft.session.finishingForTest(completedAt: end.apiTimestamp)
        session.exercises[0].workoutSessionSets[0].actualReps = 8
        session.exercises[0].workoutSessionSets[0].actualLoadValue = 70
        session.exercises[0].workoutSessionSets[0].completionState = .completed
        let strength = OuraWorkout(id: UUID(), workoutType: "Strength training", startedAt: start.apiTimestamp,
                                   endedAt: end.apiTimestamp, durationSeconds: 3590, averageBPM: 115)
        let repeatSample = OuraWorkout(id: UUID(), workoutType: strength.workoutType,
                                       startedAt: start.addingTimeInterval(20).apiTimestamp,
                                       endedAt: end.apiTimestamp, durationSeconds: 3580)
        let later = OuraWorkout(id: UUID(), workoutType: strength.workoutType, startedAt: end.apiTimestamp,
                                endedAt: end.addingTimeInterval(3600).apiTimestamp, durationSeconds: 3600)
        try journal.importWorkouts([strength, repeatSample, later])
        XCTAssertEqual(journal.movements(excluding: [draft.session]).count, 2)
        XCTAssertEqual(journal.movements(excluding: [session]).map(\.id), [later.id])
        XCTAssertEqual(journal.strengthContext(for: session)?.oura, strength)
        XCTAssertEqual(session.exercises[0].workoutSessionSets[0].actualReps, 8)
        XCTAssertEqual(session.exercises[0].workoutSessionSets[0].actualLoadValue, 70)
        XCTAssertNil(journal.record(.init(kind: .restDay, startedAt: start)))
        XCTAssertEqual(journal.entries.count, 3)
    }

    @MainActor
    func testActivityJournalKeepsBackdatedMovementInOrderAcrossRepeatedRefreshes() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let journal = ActivityJournal(database: database, scope: "history") { _ in
            throw URLError(.notConnectedToInternet)
        }
        let latest = activityFixture()
        let older = ActivityDraft(kind: .recovery, startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try journal.merge([latest])
        XCTAssertNil(journal.record(older))
        XCTAssertEqual(journal.entries.map(\.id), [latest.id, older.id])
        XCTAssertTrue(journal.hasPending)

        let saved = activityFixture(id: older.id, kind: older.kind, startedAt: older.startedAt.apiTimestamp,
                                    endedAt: nil, notes: nil, focusTags: [])
        try journal.merge([saved, latest])
        try journal.merge([latest, saved])
        XCTAssertEqual(journal.entries.map(\.id), [latest.id, older.id])
        XCTAssertFalse(journal.hasPending)
    }

    @MainActor
    func testRestDaySavesBeforeNetworkAndRetriesSameIDAfterRelaunch() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let draft = ActivityDraft(kind: .restDay, startedAt: date, notes: "  Easy day ")
        var calls: [UUID] = []
        let first = ActivityJournal(database: database, scope: "owner") { payload in
            calls.append(payload.id)
            throw URLError(.timedOut)
        }
        XCTAssertNil(first.record(draft))
        XCTAssertEqual(calls, [])
        XCTAssertEqual(first.entry(on: date)?.notes, "Easy day")
        XCTAssertNotNil(first.record(ActivityDraft(kind: .restDay, startedAt: date)))
        XCTAssertNil(first.entry(on: date.addingTimeInterval(86400)))
        await first.sync()
        XCTAssertTrue(first.hasPending)
        let saved = activityFixture(id: draft.id, kind: .restDay, startedAt: date.apiTimestamp, notes: "Easy day")
        let restored = ActivityJournal(database: database, scope: "owner") { payload in
            calls.append(payload.id)
            return saved
        }
        XCTAssertTrue(restored.hasPending)
        await restored.sync()
        await restored.sync()
        XCTAssertEqual(calls, [draft.id, draft.id])
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.entries.count, 1)
        let offline = ActivityJournal(database: database, scope: "owner") { _ in saved }
        XCTAssertEqual(offline.entry(on: date)?.pending, false)
        let other = ActivityJournal(database: database, scope: "other") { _ in saved }
        XCTAssertTrue(other.entries.isEmpty)
        XCTAssertNil(try WorkoutRotation.load(from: database))
        XCTAssertTrue(try ActiveWorkoutStore(database: database, legacyFileURL: nil).pendingWorkouts().isEmpty)
    }

    @MainActor
    func testRestDayPageReconcilesLostReplyAndKeepsUnsentDays() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let journal = ActivityJournal(database: database, scope: "a") { _ in throw URLError(.notConnectedToInternet) }
        let first = ActivityDraft(kind: .restDay, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let second = ActivityDraft(kind: .restDay, startedAt: first.startedAt.addingTimeInterval(-86400))
        XCTAssertNil(journal.record(first))
        XCTAssertNil(journal.record(second))
        let confirmed = activityFixture(id: first.id, kind: .restDay, startedAt: first.startedAt.apiTimestamp, notes: nil)
        let server = activityFixture(kind: .restDay)
        try journal.merge([activityFixture(), confirmed, server, confirmed])
        XCTAssertEqual(journal.entries.count, 4)
        XCTAssertEqual(journal.entries.filter(\.pending).map(\.id), [second.id])
        XCTAssertEqual(journal.entry(on: first.startedAt)?.pending, false)
        XCTAssertNotNil(journal.entry(on: try XCTUnwrap(server.startedAt.workoutHistoryDate)))
    }

    @MainActor
    func testRestDayWrongAcknowledgementAndUnreadableCacheStaySafe() async throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let wrong = activityFixture(kind: .restDay)
        let journal = ActivityJournal(database: database, scope: "a") { _ in wrong }
        XCTAssertNil(journal.record(ActivityDraft(kind: .restDay)))
        await journal.sync()
        XCTAssertTrue(journal.needsAttention)
        XCTAssertTrue(journal.hasPending)
        try database.save(Data([0]), forKey: "rest_days:a")
        let unavailable = ActivityJournal(database: database, scope: "a") { _ in wrong }
        XCTAssertNotNil(unavailable.record(ActivityDraft(kind: .restDay)))
        XCTAssertEqual(try database.data(forKey: "rest_days:a"), Data([0]))
    }

    @MainActor
    func testWorkoutSuggestionLoadsSuggestedTemplate() async {
        let expectedSuggestion = WorkoutSuggestion(
            workoutTemplateID: UUID(),
            workoutTemplateName: "Upper Body",
            focusTags: ["Upper Body"],
            lastRelevantAt: "2026-10-08T12:00:00.000Z"
        )
        var fetchCount = 0
        let viewModel = WorkoutSuggestionViewModel {
            fetchCount += 1
            return expectedSuggestion
        }

        await viewModel.load()

        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(viewModel.suggestion, expectedSuggestion)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testWorkoutSuggestionClearsStaleSuggestionWhenRefreshFails() async {
        let expectedSuggestion = WorkoutSuggestion(
            workoutTemplateID: UUID(),
            workoutTemplateName: "Upper Body",
            focusTags: ["Upper Body"],
            lastRelevantAt: nil
        )
        var fetchCount = 0
        let viewModel = WorkoutSuggestionViewModel {
            fetchCount += 1

            if fetchCount == 1 {
                return expectedSuggestion
            }

            throw URLError(.notConnectedToInternet)
        }

        await viewModel.load()
        XCTAssertEqual(viewModel.suggestion, expectedSuggestion)

        await viewModel.load()

        XCTAssertEqual(fetchCount, 2)
        XCTAssertNil(viewModel.suggestion)
        XCTAssertEqual(viewModel.errorMessage, "Could not load a workout suggestion.")
        XCTAssertFalse(viewModel.isLoading)
    }

    func testAPIConfigurationRejectsSessionCookieOverRemoteHTTP() {
        let configuration = APIConfiguration(
            baseURL: URL(string: "http://fitness.example")!,
            sessionCookie: "fitness_test_token"
        )

        XCTAssertThrowsError(try configuration.makeRequest(path: "/api/v1/exercises")) { error in
            XCTAssertEqual(error as? APIConfigurationError, .insecureServerURL)
        }
    }

    @MainActor
    private func logOfflineWorkout(
        _ template: WorkoutTemplate,
        store: ActiveWorkoutStore,
        day: Int,
        reps: Int,
        cancel: Bool = false
    ) async throws -> WorkoutSession {
        let date = Date(timeIntervalSince1970: TimeInterval(day * 86_400))
        let templates = WorkoutTemplatesViewModel(activeWorkoutStore: store, now: { date })
        let started = await templates.startWorkout(template: template)
        let workout = ActiveWorkoutViewModel(
            session: try XCTUnwrap(started),
            store: store,
            now: { date.addingTimeInterval(600) },
            createWorkoutSession: { _ in throw URLError(.notConnectedToInternet) }
        )
        let exercise = try XCTUnwrap(workout.selectedExercise)
        let set = try XCTUnwrap(exercise.workoutSessionSets.first { $0.completionState == .pending })
        XCTAssertTrue(workout.record(set: set, exerciseID: exercise.id, reps: reps, load: set.plannedLoadValue))
        await workout.retryPendingSync()
        let ended = cancel ? await workout.cancelWorkout() : await workout.finishWorkout()
        XCTAssertTrue(ended)
        return workout.session
    }

    private func activeWorkoutStore(box: ActiveWorkoutStoreBox) -> ActiveWorkoutStore {
        ActiveWorkoutStore(
            loadAll: { [box.state].compactMap { $0 } },
            save: { box.state = $0 },
            remove: { id in if box.state?.session.id == id { box.state = nil } }
        )
    }

    private func routineSessionStartStore(
        box: RoutineSessionStartStoreBox = RoutineSessionStartStoreBox()
    ) -> RoutineSessionStartStore {
        RoutineSessionStartStore(
            load: { box.payload },
            save: { box.payload = $0 },
            clear: { box.payload = nil }
        )
    }

    private func routineFixture(
        id routineID: UUID = UUID(),
        itemID: UUID = UUID(),
        exerciseID: UUID = UUID()
    ) -> Routine {
        Routine(
            id: routineID,
            name: "Daily Mobility",
            notes: "Move slowly.",
            archivedAt: nil,
            items: [
                RoutineItem(
                    id: itemID,
                    position: 1,
                    exerciseID: exerciseID,
                    exercise: Exercise(
                        id: exerciseID,
                        name: "Dead Bug",
                        primaryMuscleGroup: "Core",
                        secondaryMuscleGroups: [],
                        loadType: .none,
                        notes: nil,
                        externalURL: nil,
                        archivedAt: nil,
                        createdAt: "2026-10-07T12:00:00.000Z",
                        updatedAt: "2026-10-07T12:00:00.000Z",
                        lockVersion: 0
                    ),
                    targetMode: .reps,
                    sets: 3,
                    targetReps: 8,
                    targetDurationSeconds: nil,
                    notesOverride: "Each side",
                    createdAt: "2026-10-07T12:00:00.000Z",
                    updatedAt: "2026-10-07T12:00:00.000Z"
                )
            ],
            createdAt: "2026-10-07T12:00:00.000Z",
            updatedAt: "2026-10-07T12:00:00.000Z",
            lockVersion: 0
        )
    }

    private func activityFixture(
        id: UUID = UUID(),
        kind: ActivityKind = .basketball,
        startedAt: String = "2026-10-08T01:00:00.000Z",
        endedAt: String? = "2026-10-08T02:00:00.000Z",
        notes: String? = "Pickup game",
        focusTags: [String] = ["Lower Body", "Cardio"]
    ) -> Activity {
        Activity(
            id: id,
            kind: kind,
            startedAt: startedAt,
            endedAt: endedAt,
            notes: notes,
            focusTags: focusTags,
            source: .manual,
            createdAt: "2026-10-08T02:00:00.000Z",
            updatedAt: "2026-10-08T02:00:00.000Z"
        )
    }

    private func routineSessionFixture(
        id sessionID: UUID = UUID(),
        routineID: UUID = UUID(),
        itemID: UUID = UUID(),
        routineItemID: UUID = UUID(),
        exerciseID: UUID = UUID(),
        status: RoutineSessionStatus = .active
    ) -> RoutineSession {
        let completedAt = status == .completed ? "2026-10-07T12:15:00.000Z" : nil

        return RoutineSession(
            id: sessionID,
            routineID: routineID,
            routineName: "Daily Mobility",
            status: status,
            startedAt: status == .active ? Date().apiTimestamp : "2026-10-07T12:00:00.000Z",
            completedAt: completedAt,
            items: [
                RoutineSessionItem(
                    id: itemID,
                    routineItemID: routineItemID,
                    exerciseID: exerciseID,
                    position: 1,
                    exerciseName: "Dead Bug",
                    targetMode: .reps,
                    sets: 3,
                    targetReps: 8,
                    targetDurationSeconds: nil,
                    notes: "Each side",
                    completedAt: completedAt,
                    lockVersion: status == .completed ? 1 : 0
                )
            ],
            createdAt: "2026-10-07T12:00:00.000Z",
            updatedAt: completedAt ?? "2026-10-07T12:00:00.000Z",
            lockVersion: status == .completed ? 1 : 0
        )
    }

    func testTodayUsesFinishDateAndKeepsRepeatedSessionsSeparate() throws {
        var first = workoutSessionFixture()
        first.status = .completed
        first.completedAt = "2026-10-04T02:00:00.000Z"
        var second = workoutSessionFixture(templateID: first.workoutTemplateID)
        second.status = .completed
        second.completedAt = first.completedAt
        var canceled = second
        canceled.status = .canceled
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let end = try XCTUnwrap(first.completedAt?.workoutHistoryDate)
        let sessions = [first, second, canceled, workoutSessionFixture()]
        XCTAssertEqual(sessions.finished(on: end, calendar: calendar), [first, second])
        XCTAssertTrue(sessions.finished(on: end.addingTimeInterval(86400), calendar: calendar).isEmpty)
    }

    private func workoutSessionFixture(
        id sessionID: UUID = UUID(),
        templateID: UUID = UUID()
    ) -> WorkoutSession {
        let exerciseID = UUID()
        let exerciseRowID = UUID()

        return WorkoutSession(
            id: sessionID,
            workoutTemplateID: templateID,
            workoutTemplateName: "Upper",
            status: .active,
            startedAt: "2026-10-03T12:00:00.000Z",
            completedAt: nil,
            canceledAt: nil,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 0,
            exercises: [
                WorkoutSessionExercise(
                    id: exerciseRowID,
                    workoutTemplateSlotID: nil,
                    workoutTemplateExerciseOptionID: nil,
                    position: 1,
                    label: "Incline Dumbbell Press",
                    selectedExerciseID: exerciseID,
                    selectedExercise: WorkoutSessionExerciseSummary(
                        id: exerciseID,
                        name: "Incline Dumbbell Press",
                        loadType: .lb
                    ),
                    restSeconds: 180,
                    plannedWorkingLoadValue: 65,
                    progressionIncrement: 5,
                    status: .pending,
                    lockVersion: 0,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z",
                    workoutSessionSets: [
                        workoutSessionSetFixture(position: 1),
                        workoutSessionSetFixture(position: 2)
                    ]
                )
            ]
        )
    }

    private func workoutSessionSetFixture(id: UUID = UUID(), position: Int) -> WorkoutSessionSet {
        WorkoutSessionSet(
            id: id,
            workoutTemplateSetPrescriptionID: nil,
            position: position,
            setType: .working,
            targetRepMin: 5,
            targetRepMax: 8,
            loadStrategy: .workingLoad,
            prescribedLoadValue: nil,
            plannedLoadValue: 65,
            actualReps: nil,
            actualLoadValue: nil,
            completionState: .pending,
            completedAt: nil,
            lockVersion: 0,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z"
        )
    }

    private func templateExerciseSummary(id: UUID, name: String) -> TemplateExerciseSummary {
        TemplateExerciseSummary(
            id: id,
            name: name,
            primaryMuscleGroup: "Chest",
            loadType: .lb,
            archivedAt: nil
        )
    }

    private func workoutTemplateFixture(
        id templateID: UUID = UUID(),
        slotID: UUID = UUID(),
        exerciseOptions: [WorkoutTemplateExerciseOption] = []
    ) -> WorkoutTemplate {
        let exerciseID = UUID()

        return WorkoutTemplate(
            id: templateID,
            name: "Lower",
            notes: nil,
            archivedAt: nil,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 0,
            slots: [
                WorkoutTemplateSlot(
                    id: slotID,
                    position: 1,
                    label: "Squat",
                    defaultExerciseID: exerciseID,
                    defaultExercise: TemplateExerciseSummary(
                        id: exerciseID,
                        name: "Squat",
                        primaryMuscleGroup: "Legs",
                        loadType: .lb,
                        archivedAt: nil
                    ),
                    restSeconds: 180,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z",
                    lockVersion: 0,
                    exerciseOptions: exerciseOptions,
                    setPrescriptions: []
                )
            ]
        )
    }

    private func offlineWorkoutTemplateFixture() -> WorkoutTemplate {
        let templateID = UUID()
        let slotID = UUID()
        let exerciseID = UUID()
        let prescriptionID = UUID()
        let exercise = TemplateExerciseSummary(
            id: exerciseID,
            name: "Back Squat",
            primaryMuscleGroup: "Legs",
            loadType: .lb,
            archivedAt: nil
        )
        let option = WorkoutTemplateExerciseOption(
            id: UUID(),
            position: 1,
            exerciseID: exerciseID,
            exercise: exercise,
            isDefault: true,
            startingLoadValue: 65,
            nextLoadValue: nil,
            calculatedNextLoadValue: 70,
            progressionIncrement: 5,
            plannedWorkingLoadValue: 70,
            plannedSessionSets: [
                WorkoutTemplateSessionSetPlan(
                    workoutTemplateSetPrescriptionID: prescriptionID,
                    plannedLoadValue: 70
                )
            ],
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z"
        )
        let prescription = WorkoutTemplateSetPrescription(
            id: prescriptionID,
            position: 1,
            setType: .working,
            repMin: 5,
            repMax: 8,
            loadStrategy: .workingLoad,
            loadValue: nil,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z"
        )

        return WorkoutTemplate(
            id: templateID,
            name: "Lower",
            notes: nil,
            archivedAt: nil,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z",
            lockVersion: 0,
            slots: [
                WorkoutTemplateSlot(
                    id: slotID,
                    position: 1,
                    label: "Squat",
                    defaultExerciseID: exerciseID,
                    defaultExercise: exercise,
                    restSeconds: 180,
                    createdAt: "2026-10-03T12:00:00.000Z",
                    updatedAt: "2026-10-03T12:00:00.000Z",
                    lockVersion: 0,
                    exerciseOptions: [option],
                    setPrescriptions: [prescription]
                )
            ]
        )
    }

    private func workoutTemplateExerciseOptionFixture(
        exerciseID: UUID,
        name: String
    ) -> WorkoutTemplateExerciseOption {
        WorkoutTemplateExerciseOption(
            id: UUID(),
            position: 2,
            exerciseID: exerciseID,
            exercise: templateExerciseSummary(id: exerciseID, name: name),
            isDefault: false,
            startingLoadValue: 80,
            nextLoadValue: nil,
            calculatedNextLoadValue: nil,
            progressionIncrement: 10,
            createdAt: "2026-10-03T12:00:00.000Z",
            updatedAt: "2026-10-03T12:00:00.000Z"
        )
    }
}

private enum ActiveWorkoutStoreFailure: Error {
    case failed
}

private final class RoutineSessionStartStoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPayload: RoutineSessionStartPayload?

    var payload: RoutineSessionStartPayload? {
        get {
            lock.withLock {
                storedPayload
            }
        }
        set {
            lock.withLock {
                storedPayload = newValue
            }
        }
    }

    init(payload: RoutineSessionStartPayload? = nil) {
        storedPayload = payload
    }
}

private final class ActiveWorkoutStoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedState: ActiveWorkoutState?

    var state: ActiveWorkoutState? {
        get {
            lock.withLock {
                storedState
            }
        }
        set {
            lock.withLock {
                storedState = newValue
            }
        }
    }

    init(state: ActiveWorkoutState?) {
        storedState = state
    }
}

private final class URLRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?

    var request: URLRequest? {
        get {
            lock.withLock {
                storedRequest
            }
        }
        set {
            lock.withLock {
                storedRequest = newValue
            }
        }
    }
}

extension DeviceSessionAPIClient {
    static var stubbed: DeviceSessionAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return DeviceSessionAPIClient(session: URLSession(configuration: configuration))
    }
}

private final class URLProtocolStub: URLProtocol {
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
    func withLock<Result>(_ body: () -> Result) -> Result {
        lock()
        defer {
            unlock()
        }

        return body()
    }
}

private extension InputStream {
    func readData() throws -> Data {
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

private extension WorkoutSession {
    func finishingForTest(completedAt: String) -> WorkoutSession {
        var updatedSession = self
        updatedSession.status = .completed
        updatedSession.completedAt = completedAt

        for exerciseIndex in updatedSession.exercises.indices {
            updatedSession.exercises[exerciseIndex].status = .skipped

            for setIndex in updatedSession.exercises[exerciseIndex].workoutSessionSets.indices {
                updatedSession.exercises[exerciseIndex].workoutSessionSets[setIndex].completionState = .notPerformed
            }
        }

        return updatedSession
    }
}
