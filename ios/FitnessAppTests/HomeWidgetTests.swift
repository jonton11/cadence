import SwiftUI
import XCTest
@testable import FitnessApp

final class HomeWidgetTests: XCTestCase {
    private let stamp = "2026-12-16T12:00:00.000Z"

    func testDailyWidgetSeparatesReadyFromFinishedAndRevalidatesThePin() throws {
        let routine = routineFixture(name: "Shoulder care", items: 2)
        let session = routineSession(routine: routine, completed: 2)
        var journal = RoutineJournal(library: [routine], pin: routine.id, sessions: [session])
        let active = HomeWidgetPlan.routine(journal)
        XCTAssertEqual(active.readyToFinish, true)
        XCTAssertNotEqual(active.completedToday, true)
        journal.sessions.removeAll()
        var result = session
        result.status = .completed
        result.completedAt = Date.now.apiTimestamp
        journal.recent = [result]
        let finished = HomeWidgetPlan.routine(journal)
        XCTAssertEqual(finished.resultSummary, result.resultSummary)
        let url = HomeWidgetLink.routine(finished).url
        XCTAssertEqual(destination(url, signedIn: true, active: nil, rotation: nil, next: nil, pin: routine.id), .daily(routine.id))
        XCTAssertEqual(destination(url, signedIn: true, active: nil, rotation: nil, next: nil), .routines)
        XCTAssertEqual(destination(url, signedIn: false, active: nil, rotation: nil, next: nil, pin: routine.id), .none)
        XCTAssertEqual(destination(url, signedIn: true, active: nil, rotation: nil, next: nil, pin: routine.id, checklist: session.id),
                       .checklist(session.id))
    }

    func testRepeatedUpperStepsStayDistinctAndRestDoesNotAdvance() {
        let upper = template(name: "Upper", exercises: 7)
        let core = template(name: "Core & Arms", exercises: 4)
        let lowerA = template(name: "Lower A", exercises: 6)
        let lowerB = template(name: "Lower B", exercises: 5)
        var rotation = WorkoutRotation(templateIDs: [upper.id, core.id, lowerA.id, upper.id, lowerB.id])
        let templates = [upper, core, lowerA, lowerB]
        let first = face(rotation: rotation, templates: templates)
        let secondUpper = rotation.steps[3]

        XCTAssertEqual(rotation.steps[0].templateID, secondUpper.templateID)
        XCTAssertNotEqual(rotation.steps[0].id, secondUpper.id)
        XCTAssertEqual(first.kind, .upNext)
        XCTAssertEqual(first.title, "Upper")
        XCTAssertEqual(first.stepID, rotation.steps[0].id)
        XCTAssertEqual(first.stepIndex, 0)
        XCTAssertEqual(first.stepCount, 5)
        XCTAssertEqual(first.detail, "7 exercises · 1 of 5")

        let rested = face(rotation: rotation, templates: templates)
        XCTAssertEqual(rested.stepID, first.stepID)

        XCTAssertTrue(rotation.advance(after: session(template: upper, status: .completed)))
        let coreFace = face(rotation: rotation, templates: templates)
        XCTAssertEqual(coreFace.title, "Core & Arms")
        XCTAssertEqual(coreFace.stepIndex, 1)

        XCTAssertTrue(rotation.advance(after: session(template: core, status: .completed)))
        XCTAssertTrue(rotation.advance(after: session(template: lowerA, status: .completed)))
        let repeated = face(rotation: rotation, templates: templates)
        XCTAssertEqual(repeated.title, "Upper")
        XCTAssertEqual(repeated.stepID, secondUpper.id)
        XCTAssertEqual(repeated.stepIndex, 3)
        XCTAssertNotEqual(repeated.stepID, first.stepID)
        XCTAssertFalse(rotation.advance(after: session(template: upper, status: .canceled)))
        XCTAssertEqual(face(rotation: rotation, templates: templates).stepID, secondUpper.id)
    }

    func testActiveSessionOutranksAQueuedCompletion() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let upper = template(name: "Upper", exercises: 2, sets: 2)
        let lower = template(name: "Lower A", exercises: 1, sets: 1)
        var rotation = WorkoutRotation(templateIDs: [upper.id, lower.id])
        let finished = state(session(template: upper, status: .completed, loggedSets: 2, totalSets: 2), pendingUpdate: true)
        XCTAssertTrue(rotation.advance(after: finished.session))
        let resumed = state(session(template: lower, status: .active, loggedSets: 0, totalSets: 1))
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        try store.save(finished)
        try store.save(resumed)
        try database.save(JSONEncoder().encode(rotation), forKey: WorkoutRotation.key)
        try WorkoutConfigurationStore(database: database).save(
            WorkoutConfigurationSnapshot(templates: [upper, lower], exercises: [])
        )

        let snapshot = try HomeWidgetPublisher.snapshot(
            accountID: UUID(), database: database, serverURL: nil, now: date(), calendar: calendar
        )

        XCTAssertEqual(snapshot.workout.kind, .resume)
        XCTAssertEqual(snapshot.workout.sessionID, resumed.session.id)
        XCTAssertEqual(snapshot.workout.title, "Lower A")
        XCTAssertNotEqual(snapshot.workout.sessionID, finished.session.id)
    }

    func testLocalFinishShowsTheNextStepBeforeSync() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let upper = template(name: "Upper", exercises: 2)
        let core = template(name: "Core & Arms", exercises: 1)
        let rotation = WorkoutRotation(templateIDs: [upper.id, core.id])
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        var finished = state(session(template: upper, status: .completed, loggedSets: 1, totalSets: 1), pendingUpdate: true)
        finished.session.workoutTemplateID = upper.id
        try database.save(JSONEncoder().encode(rotation), forKey: WorkoutRotation.key)
        try WorkoutConfigurationStore(database: database).save(
            WorkoutConfigurationSnapshot(templates: [upper, core], exercises: [])
        )
        try store.finish(finished)

        let snapshot = try HomeWidgetPublisher.snapshot(
            accountID: UUID(), database: database, serverURL: nil, now: date(), calendar: calendar
        )
        XCTAssertEqual(snapshot.workout.kind, .upNext)
        XCTAssertEqual(snapshot.workout.title, "Core & Arms")
        XCTAssertEqual(try store.loadActive(), nil)
        XCTAssertEqual(try store.pendingWorkouts().map(\.session.id), [finished.session.id])
    }

    func testLoggedSetsIgnoreClearedSets() {
        let workout = template(name: "Upper", exercises: 1, sets: 3)
        let active = state(session(template: workout, status: .active, loggedSets: 1, totalSets: 3, clearedSets: 1))
        let face = HomeWidgetPlan.workout(
            active: active, rotation: nil, templates: [workout], libraryReady: true, suggestionTemplateID: nil
        )
        XCTAssertEqual(face.detail, "1 of 3 sets logged")
        XCTAssertEqual(face.completed, 1)
        XCTAssertEqual(face.total, 3)
    }

    func testActivityReconciliationHandlesDuplicateResumeDismissalAndStop() {
        typealias Plan = WorkoutActivityController.Plan
        let id = UUID()
        let existing = [(id: "old", session: UUID()), ("active", id), ("duplicate", id)]
        XCTAssertTrue(Plan(sessionID: id, existing: [], lastRequested: nil).start)
        let resumed = Plan(sessionID: id, existing: existing, lastRequested: id)
        XCTAssertEqual(resumed.keep, "active")
        XCTAssertEqual(resumed.end, ["old", "duplicate"])
        XCTAssertFalse(resumed.start)
        XCTAssertFalse(Plan(sessionID: id, existing: [], lastRequested: id).start)
        let stopped = Plan(sessionID: nil, existing: existing, lastRequested: id)
        XCTAssertNil(stopped.keep)
        XCTAssertFalse(stopped.start)
        XCTAssertEqual(stopped.end, ["old", "active", "duplicate"])
        XCTAssertTrue(Plan(sessionID: UUID(), existing: existing, lastRequested: id).start)
    }

    @MainActor
    func testOfflineActivityRestSurvivesResumeButNotClearDismissalOrExpiry() throws {
        typealias Content = WorkoutActivityAttributes.ContentState
        let store = ActiveWorkoutStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), legacyFileURL: nil)
        let draft = session(template: template(name: "Upper", exercises: 1), status: .active, totalSets: 2)
        let move = draft.exercises[0]
        let now = Date(timeIntervalSince1970: 1000)
        let model = ActiveWorkoutViewModel(session: draft, store: store, now: { now })
        XCTAssertTrue(model.record(set: move.workoutSessionSets[1], exerciseID: move.id, reps: 7, load: 45))
        let saved = try XCTUnwrap(store.loadActive())
        let content = Content(session: saved.session, store: store, now: now)
        XCTAssertEqual(content.completed, 1)
        XCTAssertEqual(content.target?.label, "Set 1")
        XCTAssertEqual(content.restEnd, now.addingTimeInterval(90))
        XCTAssertNil(Content(session: saved.session, store: store, now: now.addingTimeInterval(90)).restEnd)
        XCTAssertNil(Content(session: draft, store: store, now: now).restEnd)
        let old = try XCTUnwrap(store.rest(for: saved.session, at: now))
        try store.save(saved)
        let resumed = ActiveWorkoutViewModel(session: saved.session, store: store, now: { now.addingTimeInterval(10) })
        XCTAssertEqual(resumed.restEndsAt, content.restEnd)
        XCTAssertTrue(resumed.clearSet(saved.session.exercises[0].workoutSessionSets[1], exerciseID: move.id))
        XCTAssertNil(store.rest(for: saved.session, at: now))
        XCTAssertTrue(resumed.record(set: move.workoutSessionSets[0], exerciseID: move.id, reps: 8, load: 45))
        try store.dismissRest(old)
        XCTAssertEqual(store.rest(for: resumed.session, at: now)?.endsAt, now.addingTimeInterval(100))
        resumed.dismissRest()
        XCTAssertNil(store.rest(for: resumed.session, at: now))
        XCTAssertTrue(resumed.record(set: move.workoutSessionSets[1], exerciseID: move.id, reps: 6, load: 45))
        let ready = Content(session: resumed.session, store: store, now: now)
        XCTAssertNil(ready.target)
        XCTAssertNil(ready.restEnd)
        XCTAssertEqual(ready.completed, 2)
    }

    func testNextSetFollowsTrainingOrderAndClearedWarmupsOffline() {
        let workout = template(name: "Upper", exercises: 2)
        var active = session(template: workout, status: .active, totalSets: 3)
        active.exercises[0].workoutSessionSets[0].setType = .warmup
        active.exercises[0].workoutSessionSets[0].plannedLoadValue = 35
        active.exercises[0].workoutSessionSets[1].plannedLoadValue = 72.5
        active.exercises[0].workoutSessionSets.reverse()
        var other = session(template: workout, status: .active, totalSets: 1).exercises[0]
        other.position = 2
        other.selectedExercise.name = "Row"
        active.exercises.insert(other, at: 0)

        func widget() -> HomeWidgetSnapshot.Workout {
            HomeWidgetPlan.workout(active: state(active), rotation: nil, templates: [],
                                   libraryReady: false, suggestionTemplateID: nil)
        }
        let first = widget()
        XCTAssertEqual(first.nextSet, .init(exercise: "Move", label: "Warm-up 1", reps: "5–8 reps", load: "35 lb"))
        XCTAssertEqual(HomeWidgetLink.workout(first), .resume(active.id))
        active.exercises[1].workoutSessionSets[2].completionState = .completed
        XCTAssertEqual(widget().nextSet?.label, "Set 1")
        XCTAssertEqual(widget().nextSet?.load, "72.5 lb")
        active.exercises[1].workoutSessionSets[1].completionState = .attemptedButTargetNotMet
        active.exercises[1].workoutSessionSets[0].completionState = .notPerformed
        XCTAssertEqual(widget().nextSet?.exercise, "Row")
        active.exercises[0].workoutSessionSets[0].completionState = .completed
        XCTAssertNil(widget().nextSet)
        active.exercises[1].workoutSessionSets[2].completionState = .pending
        XCTAssertEqual(widget().nextSet, first.nextSet)
        active.status = .canceled
        XCTAssertNil(widget().nextSet)
    }

    func testWidgetAndRepSheetUseMatchingHistoryAndSwapTogether() throws {
        let workout = template(name: "Upper", exercises: 1)
        var active = session(template: workout, status: .active, totalSets: 1)
        active.exercises[0].workoutSessionSets[0].targetRepMax = 5
        var previous = session(template: workout, status: .completed, loggedSets: 1, totalSets: 1)
        previous.startedAt = "2026-12-15T12:00:00Z"
        previous.exercises[0].selectedExerciseID = active.exercises[0].selectedExerciseID
        previous.exercises[0].workoutSessionSets[0].actualLoadValue = 45
        let history = RecentWorkouts(sessions: [previous])
        let selection = try XCTUnwrap(SetEntry.next(in: active, history: history))
        XCTAssertEqual(selection.weight, 45)
        XCTAssertEqual(selection.widgetTarget.load, "45 lb")
        XCTAssertEqual(selection.widgetTarget.reps, "5 reps")
        let replacement = WorkoutSessionExerciseSummary(id: UUID(), name: "Pull-up", loadType: .bodyweight)
        active.exercises[0].selectedExerciseID = replacement.id
        active.exercises[0].selectedExercise = replacement
        let changed = try XCTUnwrap(SetEntry.next(in: active, history: history))
        XCTAssertEqual(changed.widgetTarget.exercise, "Pull-up")
        XCTAssertNil(changed.widgetTarget.load)
        XCTAssertNil(changed.weight)
    }

    @MainActor
    func testWidgetChecklistRendersWithRestoredOfflineProgressOutsideTabView() throws {
        let routine = routineFixture(name: "Mobility", items: 5)
        let session = routineSession(routine: routine, completed: 2)
        let store = RoutineJournalStore(database: try FitnessLocalDatabase(isStoredInMemoryOnly: true), key: "widget")
        try store.save(RoutineJournal(library: [routine], pin: routine.id, sessions: [session]))
        let routines = RoutinesViewModel(
            listRoutines: { throw URLError(.notConnectedToInternet) },
            listActiveSessions: { throw URLError(.notConnectedToInternet) },
            startRoutineSession: { _ in throw URLError(.notConnectedToInternet) },
            updateRoutineSessionItem: { _, _ in throw URLError(.notConnectedToInternet) },
            completeRoutineSession: { _, _ in throw URLError(.notConnectedToInternet) },
            routineSessionStartStore: .live, store: store
        )

        // Widget sheets are presented outside the tab content and its environment.
        let sheet = HomeWidgetSheet(presentation: .checklist(session.id), router: HomeWidgetRouter(), routines: routines)
        let host = UIHostingController(rootView: sheet)
        let size = host.sizeThatFits(in: CGSize(width: 375, height: 667))
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertEqual(routines.activeSessions.map(\.id), [session.id])
        XCTAssertEqual(routines.active(for: routine)?.completedItemCount, 2)
    }

    func testPinnedRoutineFollowsRenameUnpinArchiveAndCompletion() {
        let routine = routineFixture(name: "Mobility", items: 5)
        var journal = RoutineJournal(library: [routine], pin: routine.id)
        let open = HomeWidgetPlan.routine(journal)
        XCTAssertEqual(open.title, "Mobility")
        XCTAssertEqual(open.detail, "5 exercises")
        XCTAssertNil(open.sessionID)

        var renamed = routine
        renamed.name = "Evening mobility"
        journal.library = [renamed]
        XCTAssertEqual(HomeWidgetPlan.routine(journal).title, "Evening mobility")

        let session = routineSession(routine: routine, completed: 3)
        journal.sessions = [session]
        let progress = HomeWidgetPlan.routine(journal)
        XCTAssertEqual(progress.detail, "3 of 5 complete")
        XCTAssertEqual(progress.sessionID, session.id)

        journal.sessions[0].status = .completed
        XCTAssertNil(HomeWidgetPlan.routine(journal).sessionID)
        XCTAssertEqual(HomeWidgetPlan.routine(journal).detail, "5 exercises")

        journal.pin = nil
        XCTAssertEqual(HomeWidgetPlan.routine(journal).kind, .empty)

        journal.pin = routine.id
        journal.library = []
        XCTAssertEqual(HomeWidgetPlan.routine(journal).kind, .empty)
        XCTAssertEqual(HomeWidgetPlan.routine(journal).title, "No daily routine")
    }

    func testSnapshotStaysReadableAcrossARestDayAndExpiresAfterTheSecondMidnight() throws {
        var store = HomeWidgetStore.live
        store.account = UUID().uuidString
        defer { store.clear() }
        let now = date()
        let snapshot = HomeWidgetPlan.make(
            accountID: UUID(), active: nil, rotation: nil, templates: [], libraryReady: true,
            suggestionTemplateID: nil, journal: RoutineJournal(), now: now, calendar: calendar
        )
        try store.write(snapshot)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: now)!
        XCTAssertEqual(store.read(at: nextDay)?.workout.title, "Your first workout")
        XCTAssertNil(store.read(at: snapshot.expiresAt))
        XCTAssertEqual(
            HomeWidgetTimeline.nextMidnight(after: now, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 17))
        )
    }

    func testStoreReplacesAtomicallyAndDropsCorruptExpiredAndUnknownVersions() throws {
        var store = HomeWidgetStore.live
        store.account = UUID().uuidString
        defer { store.clear() }
        let account = UUID()
        var snapshot = sampleSnapshot(accountID: account)
        try store.write(snapshot)
        snapshot.accountID = UUID()
        snapshot.workout.title = "Lower B"
        try store.write(snapshot)
        XCTAssertEqual(store.read(at: snapshot.writtenAt)?.accountID, snapshot.accountID)
        XCTAssertEqual(store.read(at: snapshot.writtenAt)?.workout.title, "Lower B")
        XCTAssertNil(HomeWidgetStore.decode(Data("not json".utf8), at: snapshot.writtenAt))
        var object = try JSONSerialization.jsonObject(with: HomeWidgetCoding.encoder.encode(snapshot)) as! [String: Any]
        object["version"] = HomeWidgetSnapshot.version - 1
        XCTAssertNil(HomeWidgetStore.decode(try JSONSerialization.data(withJSONObject: object), at: snapshot.writtenAt))

        object["version"] = HomeWidgetSnapshot.version
        object["expiresAt"] = snapshot.writtenAt.timeIntervalSince1970 - 10
        XCTAssertNil(HomeWidgetStore.decode(try JSONSerialization.data(withJSONObject: object), at: snapshot.writtenAt))

        store.clear()
        XCTAssertNil(store.read(at: snapshot.writtenAt))
        let encoded = String(data: try HomeWidgetCoding.encoder.encode(snapshot), encoding: .utf8)!
        for secret in ["email", "password", "token", "health", "steps", "weight"] {
            XCTAssertFalse(encoded.lowercased().contains(secret))
        }
    }

    func testLinksRoundTripAndNeverMutateWhenTheyAreStaleOrSignedOut() {
        let templateID = UUID()
        let stepID = UUID()
        let sessionID = UUID()
        let routineID = UUID()
        let checklistID = UUID()
        var rotation = WorkoutRotation(templateIDs: [templateID, UUID()])
        rotation.nextID = stepID
        rotation.steps[0].id = stepID

        let review = HomeWidgetLink.review(template: templateID, step: stepID)
        XCTAssertEqual(HomeWidgetLink(review.url), review)
        XCTAssertEqual(destination(review.url, signedIn: true, active: nil, rotation: rotation, next: templateID), .review(templateID))
        XCTAssertEqual(destination(review.url, signedIn: false, active: nil, rotation: rotation, next: templateID), .none)
        XCTAssertEqual(
            destination(HomeWidgetLink.review(template: templateID, step: UUID()).url, signedIn: true, active: nil, rotation: rotation, next: templateID),
            .none
        )
        XCTAssertEqual(destination(review.url, signedIn: true, active: sessionID, rotation: rotation, next: templateID), .resume(sessionID))

        let resume = HomeWidgetLink.resume(sessionID)
        XCTAssertEqual(HomeWidgetLink(resume.url), resume)
        XCTAssertEqual(destination(resume.url, signedIn: true, active: sessionID, rotation: nil, next: nil), .resume(sessionID))
        XCTAssertEqual(destination(resume.url, signedIn: true, active: UUID(), rotation: nil, next: nil), .none)

        let checklist = HomeWidgetLink.checklist(routine: routineID, session: checklistID)
        XCTAssertEqual(HomeWidgetLink(checklist.url), checklist)
        XCTAssertEqual(
            destination(checklist.url, signedIn: true, active: nil, rotation: nil, next: nil, pin: routineID, checklist: checklistID),
            .checklist(checklistID)
        )
        XCTAssertEqual(
            destination(checklist.url, signedIn: true, active: nil, rotation: nil, next: nil, pin: routineID, checklist: nil),
            .routines
        )
        XCTAssertEqual(destination(HomeWidgetLink.picker.url, signedIn: true, active: nil, rotation: nil, next: nil, pin: nil, checklist: nil), .routines)
        XCTAssertEqual(destination(URL(string: "cadence://widget/nope")!, signedIn: true, active: nil, rotation: nil, next: nil), .none)
    }

    func testOnlyWidgetInputsTriggerPublication() {
        for key in [WorkoutConfigurationSnapshot.storageKey, WorkoutRotation.key, ActiveWorkoutStore.historyKey,
                    HomeWidgetPublisher.cueKey, ActiveWorkoutStore.prefix + UUID().uuidString,
                    RoutineJournalStore.storageKey(server: nil)] {
            XCTAssertTrue(HomeWidgetPublisher.affectsWidget(key))
        }
        for key in ["health_sync", "unrelated"] {
            XCTAssertFalse(HomeWidgetPublisher.affectsWidget(key))
        }
    }

    func testSeparateDatabaseSavesDoNotPublishTheSharedSnapshot() throws {
        let database = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let before = HomeWidgetStore.live.read(at: Date())
        try database.save(Data("{}".utf8), forKey: "unrelated")
        XCTAssertEqual(HomeWidgetStore.live.read(at: Date())?.accountID, before?.accountID)
        XCTAssertEqual(HomeWidgetStore.live.read(at: Date())?.writtenAt, before?.writtenAt)
    }

    private func face(rotation: WorkoutRotation, templates: [WorkoutTemplate]) -> HomeWidgetSnapshot.Workout {
        HomeWidgetPlan.workout(
            active: nil, rotation: rotation, templates: templates, libraryReady: false, suggestionTemplateID: nil
        )
    }

    private func destination(
        _ url: URL,
        signedIn: Bool,
        active: UUID?,
        rotation: WorkoutRotation?,
        next: UUID?,
        pin: UUID? = nil,
        checklist: UUID? = nil
    ) -> HomeWidgetDestination {
        HomeWidgetPlan.destination(
            for: url,
            signedIn: signedIn,
            activeSessionID: active,
            rotation: rotation,
            nextTemplateID: next,
            pinnedRoutineID: pin,
            activeRoutineSessionID: checklist
        )
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -8 * 60 * 60)!
        return calendar
    }

    private func date() -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 21, minute: 30))!
    }

    private func sampleSnapshot(accountID: UUID) -> HomeWidgetSnapshot {
        HomeWidgetPlan.make(
            accountID: accountID, active: nil, rotation: nil, templates: [template(name: "Upper", exercises: 1)],
            libraryReady: false, suggestionTemplateID: nil, journal: RoutineJournal(), now: date(), calendar: calendar
        )
    }

    private func template(name: String, exercises: Int, sets: Int = 1) -> WorkoutTemplate {
        let slots = (0..<exercises).map { index in
            let exerciseID = UUID()
            let exercise = TemplateExerciseSummary(
                id: exerciseID, name: "Move \(index)", primaryMuscleGroup: "", loadType: .lb, archivedAt: nil
            )
            let prescriptions = (0..<sets).map { position in
                WorkoutTemplateSetPrescription(
                    id: UUID(), position: position + 1, setType: .working, repMin: 5, repMax: 8,
                    loadStrategy: .none, loadValue: nil, createdAt: stamp, updatedAt: stamp
                )
            }
            return WorkoutTemplateSlot(
                id: UUID(), position: index + 1, label: exercise.name, defaultExerciseID: exerciseID,
                defaultExercise: exercise, restSeconds: 90, createdAt: stamp, updatedAt: stamp, lockVersion: 0,
                exerciseOptions: [
                    WorkoutTemplateExerciseOption(
                        id: UUID(), position: 1, exerciseID: exerciseID, exercise: exercise, isDefault: true,
                        startingLoadValue: nil, nextLoadValue: nil, calculatedNextLoadValue: nil, progressionIncrement: nil,
                        createdAt: stamp, updatedAt: stamp
                    )
                ],
                setPrescriptions: prescriptions
            )
        }
        return WorkoutTemplate(
            id: UUID(), name: name, notes: nil, archivedAt: nil, createdAt: stamp, updatedAt: stamp,
            lockVersion: 0, slots: slots
        )
    }

    private func session(
        template: WorkoutTemplate,
        status: WorkoutSessionStatus,
        loggedSets: Int = 0,
        totalSets: Int = 0,
        clearedSets: Int = 0
    ) -> WorkoutSession {
        let sets = (0..<totalSets).map { index in
            let state: WorkoutSessionSetCompletionState = {
                if index < loggedSets { return .completed }
                if index < loggedSets + clearedSets { return .notPerformed }
                return .pending
            }()
            return WorkoutSessionSet(
                id: UUID(), workoutTemplateSetPrescriptionID: nil, position: index + 1, setType: .working,
                targetRepMin: 5, targetRepMax: 8, loadStrategy: .none, prescribedLoadValue: nil, plannedLoadValue: nil,
                actualReps: state == .completed ? 8 : nil, actualLoadValue: nil, completionState: state,
                completedAt: nil, lockVersion: 0, createdAt: stamp, updatedAt: stamp
            )
        }
        let exerciseID = UUID()
        let exercise = WorkoutSessionExercise(
            id: UUID(), workoutTemplateSlotID: nil, workoutTemplateExerciseOptionID: nil, position: 1, label: "Move",
            selectedExerciseID: exerciseID,
            selectedExercise: WorkoutSessionExerciseSummary(id: exerciseID, name: "Move", loadType: .lb),
            restSeconds: 90, plannedWorkingLoadValue: nil, progressionIncrement: nil, status: .pending, lockVersion: 0,
            createdAt: stamp, updatedAt: stamp, workoutSessionSets: sets
        )
        return WorkoutSession(
            id: UUID(), workoutTemplateID: template.id, workoutTemplateName: template.name, status: status,
            startedAt: stamp, completedAt: status == .completed ? stamp : nil, canceledAt: nil,
            createdAt: stamp, updatedAt: stamp, lockVersion: 0, exercises: totalSets == 0 ? [] : [exercise]
        )
    }

    private func state(_ session: WorkoutSession, pendingUpdate: Bool = false) -> ActiveWorkoutState {
        ActiveWorkoutState(
            session: session,
            pendingSessionUpdate: pendingUpdate
                ? PendingWorkoutSessionUpdate(
                    sessionID: session.id,
                    payload: WorkoutSessionStatusPayload(status: .completed, completedAt: stamp, canceledAt: nil, lockVersion: 0)
                )
                : nil
        )
    }

    private func routineFixture(name: String, items: Int) -> Routine {
        let rows = (0..<items).map { index in
            let exercise = Exercise(
                id: UUID(), name: "Move \(index)", primaryMuscleGroup: "", secondaryMuscleGroups: [], loadType: .none,
                notes: nil, externalURL: nil, archivedAt: nil, createdAt: stamp, updatedAt: stamp, lockVersion: 0
            )
            return RoutineItem(
                id: UUID(), position: index + 1, exerciseID: exercise.id, exercise: exercise, targetMode: .completionOnly,
                sets: nil, targetReps: nil, targetDurationSeconds: nil, notesOverride: nil, createdAt: stamp, updatedAt: stamp
            )
        }
        return Routine(
            id: UUID(), name: name, notes: nil, archivedAt: nil, items: rows, createdAt: stamp, updatedAt: stamp, lockVersion: 0
        )
    }

    private func routineSession(routine: Routine, completed: Int) -> RoutineSession {
        let items = routine.items.enumerated().map { index, item in
            RoutineSessionItem(
                id: UUID(), routineItemID: item.id, exerciseID: item.exerciseID, position: item.position,
                exerciseName: item.exercise.name, targetMode: .completionOnly, sets: nil, targetReps: nil,
                targetDurationSeconds: nil, notes: nil, completedAt: index < completed ? stamp : nil, lockVersion: 0
            )
        }
        return RoutineSession(
            id: UUID(), routineID: routine.id, routineName: routine.name, status: .active, startedAt: stamp,
            completedAt: nil, items: items, createdAt: stamp, updatedAt: stamp, lockVersion: 0
        )
    }
}
