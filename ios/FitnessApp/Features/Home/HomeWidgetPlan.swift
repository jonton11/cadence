import Foundation

enum HomeWidgetDestination: Equatable {
    case review(UUID)
    case resume(UUID)
    case checklist(UUID)
    case daily(UUID)
    case routines
    case none
}

enum HomeWidgetPlan {
    static func make(
        accountID: UUID,
        active: ActiveWorkoutState?,
        rotation: WorkoutRotation?,
        templates: [WorkoutTemplate],
        libraryReady: Bool,
        suggestionTemplateID: UUID?,
        journal: RoutineJournal,
        now: Date,
        calendar: Calendar,
        history: @autoclosure () -> RecentWorkouts = RecentWorkouts()
    ) -> HomeWidgetSnapshot {
        HomeWidgetSnapshot(
            version: HomeWidgetSnapshot.version,
            accountID: accountID,
            writtenAt: now,
            expiresAt: HomeWidgetTimeline.expiry(writtenAt: now, calendar: calendar),
            reloadAt: HomeWidgetTimeline.nextMidnight(after: now, calendar: calendar),
            workout: workout(
                active: active,
                rotation: rotation,
                templates: templates,
                libraryReady: libraryReady,
                suggestionTemplateID: suggestionTemplateID,
                history: history()
            ),
            routine: routine(journal, now: now, calendar: calendar)
        )
    }

    static func workout(
        active: ActiveWorkoutState?,
        rotation: WorkoutRotation?,
        templates: [WorkoutTemplate],
        libraryReady: Bool,
        suggestionTemplateID: UUID?,
        history: @autoclosure () -> RecentWorkouts = RecentWorkouts()
    ) -> HomeWidgetSnapshot.Workout {
        if let active, active.session.status == .active {
            let counts = setCounts(active.session)
            return HomeWidgetSnapshot.Workout(
                kind: .resume,
                title: active.session.workoutTemplateName,
                detail: loggedDetail(completed: counts.completed, total: counts.total),
                sessionID: active.session.id,
                templateID: active.session.workoutTemplateID,
                stepID: nil,
                stepIndex: nil,
                stepCount: 0,
                completed: counts.completed,
                total: counts.total,
                nextSet: SetEntry.next(in: active.session, history: history())?.widgetTarget
            )
        }

        let ready = templates.filter { $0.archivedAt == nil && $0.canStart }
        if templates.isEmpty {
            return libraryReady
                ? face(.empty, title: "Your first workout", detail: "Save a workout in Cadence to see it here.")
                : face(.empty, title: "No workouts on this phone", detail: "Open Cadence once you can reach your server.")
        }

        if let rotation {
            guard let step = rotation.next,
                  let template = ready.first(where: { $0.id == step.templateID }),
                  let index = rotation.steps.firstIndex(where: { $0.id == step.id }) else {
                return face(.unavailable, title: "Workout unavailable", detail: "Update your split in Cadence.")
            }
            let exercises = template.slots.count
            return HomeWidgetSnapshot.Workout(
                kind: .upNext,
                title: template.name,
                detail: "\(exercises) \(exercises == 1 ? "exercise" : "exercises") · \(index + 1) of \(rotation.steps.count)",
                sessionID: nil,
                templateID: template.id,
                stepID: step.id,
                stepIndex: index,
                stepCount: rotation.steps.count,
                completed: index,
                total: rotation.steps.count
            )
        }

        if libraryReady, let suggestionTemplateID,
           let template = ready.first(where: { $0.id == suggestionTemplateID }) {
            return savedFace(template, kind: .suggested)
        }
        if let template = ready.first {
            return savedFace(template, kind: .saved)
        }
        if !templates.contains(where: \.canStart) {
            return face(.setup, title: "Finish your workout plan", detail: "Add exercises in Cadence.")
        }
        return face(.choose, title: "Choose a workout", detail: "Open Cadence to pick a saved workout.")
    }

    static func routine(_ journal: RoutineJournal, now: Date = .now, calendar: Calendar = .current) -> HomeWidgetSnapshot.Routine {
        guard let pin = journal.pin, let routine = journal.library.first(where: { $0.id == pin }) else {
            return HomeWidgetSnapshot.Routine(
                kind: .empty,
                title: "No daily routine",
                detail: "Add one in Routines.",
                routineID: nil,
                sessionID: nil,
                completed: 0,
                total: 0
            )
        }
        let active = journal.resumable(on: now, calendar: calendar).first { $0.routineID == routine.id }
        if let active {
            return HomeWidgetSnapshot.Routine(
                kind: .pinned,
                title: routine.name,
                detail: active.progressLabel,
                routineID: routine.id,
                sessionID: active.id,
                completed: active.loggedSets,
                total: active.totalSets,
                readyToFinish: active.items.allSatisfy(\.isCompleted)
            )
        }
        let result = journal.latestResult(routine.id, on: now, calendar: calendar)
        return HomeWidgetSnapshot.Routine(
            kind: .pinned,
            title: routine.name,
            detail: routine.itemCountLabel,
            routineID: routine.id,
            sessionID: nil,
            completed: 0,
            total: routine.items.count,
            completedToday: result != nil,
            resultSummary: result?.resultSummary
        )
    }

    static func nextTemplateID(
        active: ActiveWorkoutState?,
        rotation: WorkoutRotation?,
        templates: [WorkoutTemplate],
        libraryReady: Bool,
        suggestionTemplateID: UUID?
    ) -> UUID? {
        let face = workout(
            active: active,
            rotation: rotation,
            templates: templates,
            libraryReady: libraryReady,
            suggestionTemplateID: suggestionTemplateID
        )
        guard face.kind == .upNext || face.kind == .suggested || face.kind == .saved else { return nil }
        return face.templateID
    }

    static func destination(
        for url: URL,
        signedIn: Bool,
        activeSessionID: UUID?,
        rotation: WorkoutRotation?,
        nextTemplateID: UUID?,
        pinnedRoutineID: UUID?,
        activeRoutineSessionID: UUID?
    ) -> HomeWidgetDestination {
        guard signedIn, let link = HomeWidgetLink(url) else { return .none }
        switch link {
        case .resume(let sessionID):
            return sessionID == activeSessionID ? .resume(sessionID) : .none
        case .review(let templateID, let stepID):
            if let activeSessionID { return .resume(activeSessionID) }
            guard templateID == nextTemplateID else { return .none }
            if let rotation {
                guard stepID == rotation.nextID, rotation.next?.templateID == templateID else { return .none }
            } else if stepID != nil {
                return .none
            }
            return .review(templateID)
        case .checklist(let routineID, let sessionID):
            guard routineID == pinnedRoutineID, sessionID == activeRoutineSessionID else { return .routines }
            return .checklist(sessionID)
        case .daily(let id):
            guard id == pinnedRoutineID else { return .routines }
            if let activeRoutineSessionID { return .checklist(activeRoutineSessionID) }
            return .daily(id)
        case .picker:
            return .routines
        case .home:
            return .none
        }
    }

    static func setCounts(_ session: WorkoutSession) -> (completed: Int, total: Int) {
        let sets = session.exercises.flatMap(\.workoutSessionSets)
        return (sets.filter { $0.completionState.isPerformed }.count, sets.count)
    }

    private static func loggedDetail(completed: Int, total: Int) -> String {
        let noun = total == 1 ? "set" : "sets"
        return "\(completed) of \(total) \(noun) logged"
    }

    private static func savedFace(_ template: WorkoutTemplate, kind: HomeWidgetSnapshot.Workout.Kind) -> HomeWidgetSnapshot.Workout {
        HomeWidgetSnapshot.Workout(
            kind: kind,
            title: template.name,
            detail: template.summary,
            sessionID: nil,
            templateID: template.id,
            stepID: nil,
            stepIndex: nil,
            stepCount: 0,
            completed: 0,
            total: template.slots.count
        )
    }

    private static func face(
        _ kind: HomeWidgetSnapshot.Workout.Kind,
        title: String,
        detail: String
    ) -> HomeWidgetSnapshot.Workout {
        HomeWidgetSnapshot.Workout(
            kind: kind,
            title: title,
            detail: detail,
            sessionID: nil,
            templateID: nil,
            stepID: nil,
            stepIndex: nil,
            stepCount: 0,
            completed: 0,
            total: 0
        )
    }
}
