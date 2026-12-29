import SwiftUI

@MainActor
final class HomeWidgetRouter: ObservableObject {
    enum Presentation: Identifiable, Equatable {
        case review(UUID)
        case resume(UUID)
        case checklist(UUID)
        case daily(UUID)

        var id: String {
            switch self {
            case .review(let templateID): "review-\(templateID)"
            case .resume(let sessionID): "resume-\(sessionID)"
            case .daily(let id): "daily-\(id)"
            case .checklist(let sessionID): "checklist-\(sessionID)"
            }
        }
    }

    var visibleWorkout: UUID?
    @Published var repsRequestedFor: UUID?
    @Published var presentation: Presentation?
    @Published var showRoutines = false
    @Published private(set) var refreshToken = 0

    func open(_ url: URL) {
        guard let link = HomeWidgetLink(url), (try? APICredentialsStorage.load()) != nil else { return }
        let active = try? ActiveWorkoutStore.live.loadActive()
        let rotation = try? WorkoutRotation.load()
        let templates = (try? WorkoutConfigurationStore.live.load())?.templates ?? []
        let cue = try? FitnessLocalDatabase.shared.data(forKey: HomeWidgetPublisher.cueKey).flatMap {
            try HomeWidgetCoding.decoder.decode(HomeWidgetLibraryCue.self, from: $0)
        }
        let journal = (try? RoutineJournalStore.live.load()) ?? RoutineJournal()
        let pinned = journal.library.first { $0.id == journal.pin }
        let checklist = pinned.flatMap { routine in
            journal.resumable(on: .now).first { $0.routineID == routine.id }
        }
        let next = HomeWidgetPlan.nextTemplateID(
            active: active,
            rotation: rotation,
            templates: templates,
            libraryReady: cue?.libraryReady ?? false,
            suggestionTemplateID: cue?.suggestionTemplateID
        )
        let destination = HomeWidgetPlan.destination(
            for: url,
            signedIn: true,
            activeSessionID: active?.session.status == .active ? active?.session.id : nil,
            rotation: rotation,
            nextTemplateID: next,
            pinnedRoutineID: pinned?.id,
            activeRoutineSessionID: checklist?.id
        )
        if case .resume(let sessionID) = destination, link == .resume(sessionID) {
            repsRequestedFor = sessionID
        } else {
            repsRequestedFor = nil
        }
        apply(destination)
    }

    func reset() {
        visibleWorkout = nil
        repsRequestedFor = nil
        presentation = nil
        showRoutines = false
    }

    func notePresentationEnded() {
        refreshToken += 1
    }

    private func apply(_ destination: HomeWidgetDestination) {
        switch destination {
        case .review(let templateID):
            showRoutines = false
            presentation = .review(templateID)
        case .resume(let sessionID):
            showRoutines = false
            if visibleWorkout != sessionID { presentation = .resume(sessionID) }
        case .checklist(let sessionID):
            showRoutines = false
            presentation = .checklist(sessionID)
        case .daily(let id):
            showRoutines = false
            presentation = .daily(id)
        case .routines:
            presentation = nil
            showRoutines = true
        case .none:
            presentation = nil
            showRoutines = false
        }
    }
}

struct HomeWidgetSheet: View {
    let presentation: HomeWidgetRouter.Presentation
    @ObservedObject var router: HomeWidgetRouter
    @ObservedObject var routines: RoutinesViewModel
    @StateObject private var workouts = WorkoutTemplatesViewModel()

    var body: some View {
        if case .daily(let id) = presentation, let routine = routines.pinned, routine.id == id {
            DailySheet(viewModel: routines, route: DailyRoute(routine: routine, sessionID: routines.active(for: routine)?.id))
        } else {
            sessionSheet
        }
    }

    private var sessionSheet: some View {
        NavigationStack {
            switch presentation {
            case .daily:
                unavailable("This routine is no longer on Today.")
            case .review(let templateID):
                if let template = storedTemplate(templateID) {
                    WorkoutPreview(
                        template: template,
                        canStart: workouts.activeSession == nil,
                        allowsEditing: false
                    ) {
                        Task {
                            guard let session = await workouts.startWorkout(template: template) else { return }
                            router.presentation = .resume(session.id)
                        }
                    } edit: {}
                } else {
                    unavailable("That workout is no longer next.")
                }
            case .resume(let sessionID):
                if let state = try? ActiveWorkoutStore.live.loadActive(),
                   state.session.status == .active, state.session.id == sessionID {
                    ActiveWorkoutView(session: state.session, workoutTemplate: state.workoutTemplate)
                } else {
                    unavailable("That workout is no longer in progress.")
                }
            case .checklist(let sessionID):
                if routines.activeSessions.contains(where: { $0.id == sessionID }) {
                    ActiveRoutineView(viewModel: routines, sessionID: sessionID)
                } else {
                    unavailable("That routine is no longer in progress.")
                }
            }
        }
        .task { workouts.refreshActiveSession() }
        .alert("Couldn’t start workout", isPresented: Binding(
            get: { workouts.errorMessage != nil },
            set: { if !$0 { workouts.errorMessage = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(workouts.errorMessage ?? "") }
    }

    private func storedTemplate(_ id: UUID) -> WorkoutTemplate? {
        (try? WorkoutConfigurationStore.live.load())?.templates.first { $0.id == id }
    }

    private func unavailable(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Open Today", systemImage: "house")
        } description: {
            Text(message)
        }
        .background(FitnessPalette.canvas)
    }
}
