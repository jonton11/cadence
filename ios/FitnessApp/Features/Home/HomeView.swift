import SwiftUI

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var activityViewModel: ActivitiesViewModel
    @StateObject private var workoutViewModel: WorkoutTemplatesViewModel
    @StateObject private var suggestionViewModel: WorkoutSuggestionViewModel
    @State private var presentedKind: ActivityKind?
    @State private var creatingWorkout = false
    @State private var activeWorkoutSession: WorkoutSession?
    @State private var rotation: WorkoutRotation?
    @State private var editingRotation = false
    @State private var previousWorkoutID: UUID?
    @EnvironmentObject private var routines: RoutinesViewModel
    @EnvironmentObject private var widgetRouter: HomeWidgetRouter
    @State private var presentedRoutine: RoutineSession?
    @State private var health = TodayHealth()
    @State private var date = Date.now
    @State private var nutrition: TodayNutrition?
    private let nutritionEnabled: Bool
    private let healthEnabled: Bool
    private let onShowWorkouts: () -> Void

    init(
        activityViewModel: ActivitiesViewModel = ActivitiesViewModel(),
        workoutViewModel: WorkoutTemplatesViewModel = WorkoutTemplatesViewModel(),
        suggestionViewModel: WorkoutSuggestionViewModel = WorkoutSuggestionViewModel(),
        healthEnabled: Bool = false,
        nutritionEnabled: Bool = false,
        onShowWorkouts: @escaping () -> Void = {}
    ) {
        _activityViewModel = StateObject(wrappedValue: activityViewModel)
        _workoutViewModel = StateObject(wrappedValue: workoutViewModel)
        _suggestionViewModel = StateObject(wrappedValue: suggestionViewModel)
        self.healthEnabled = healthEnabled
        self.nutritionEnabled = nutritionEnabled
        self.onShowWorkouts = onShowWorkouts
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    dateHeader
                    training
                    if let message = workoutViewModel.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(FitnessPalette.danger)
                    }
                    if let routine = routines.pinned {
                        pinnedRoutine(routine)
                        if let error = routines.errorMessage {
                            Text(error).font(.footnote).foregroundStyle(FitnessPalette.danger)
                        }
                    }
                    if healthEnabled { TodayHealthTiles(health: health) }
                    if healthEnabled, nutritionEnabled, let nutrition {
                        NutritionCard(nutrition: nutrition)
                    }
                    journalActions
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(FitnessPalette.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                date = .now
                await refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                date = .now
                publishWidgetCue()
            }
            .task(id: healthEnabled && scenePhase == .active ? date : nil) {
                guard healthEnabled, scenePhase == .active else { return }
                let snapshot = await TodayHealth.read()
                if !Task.isCancelled { health = snapshot }
            }
            .task(id: healthEnabled && nutritionEnabled && scenePhase == .active ? date : nil) {
                guard healthEnabled, nutritionEnabled else {
                    nutrition = nil
                    return
                }
                guard scenePhase == .active else { return }
                let snapshot = await TodayNutrition.read()
                if !Task.isCancelled { nutrition = snapshot }
            }
            .onChange(of: healthEnabled) { _, enabled in
                if !enabled { health = TodayHealth() }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                date = .now
                HomeWidgetPublisher.refreshShared()
                reloadLocal()
                await ActiveWorkoutStore.live.refreshRecentWorkouts()
                reloadLocal()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await workoutViewModel.load()
                await suggestionViewModel.load()
                publishWidgetCue()
            }
            .onChange(of: widgetRouter.refreshToken) { _, _ in
                reloadLocal()
                workoutViewModel.refreshActiveSession()
            }
            .sheet(item: $presentedRoutine) { session in
                NavigationStack {
                    ActiveRoutineView(viewModel: routines, sessionID: session.id)
                }
            }
            .sheet(isPresented: $editingRotation, onDismiss: reloadLocal) {
                RotationEditor(rotation: rotation, templates: ready, previous: previousWorkoutID)
            }
            .sheet(isPresented: $creatingWorkout) {
                WorkoutTemplateFormView(template: nil, viewModel: workoutViewModel)
            }
            .sheet(item: $presentedKind) { kind in
                NavigationStack {
                    ActivityFormView(kind: kind, viewModel: activityViewModel) {
                        await suggestionViewModel.load()
                        publishWidgetCue()
                    }
                }
            }
            .sheet(item: $activeWorkoutSession) { session in
                NavigationStack {
                    ActiveWorkoutView(
                        session: session,
                        workoutTemplate: workoutViewModel.activeWorkoutTemplate
                    )
                }
                .onDisappear {
                    reloadLocal()
                    workoutViewModel.refreshActiveSession()
                    Task {
                        await suggestionViewModel.load()
                        publishWidgetCue()
                    }
                }
            }
        }
    }

    private var dateHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Today")
                    .font(.largeTitle.bold())
                    .foregroundStyle(FitnessPalette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
            Spacer()
            if !ready.isEmpty || rotation != nil {
                Button { editingRotation = true } label: {
                    Label("Rotation", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder
    private var training: some View {
        if let active = workoutViewModel.activeSession {
            trainingCard(
                heading: "In progress", title: active.workoutTemplateName,
                detail: nil, actionTitle: "Resume workout", shortTitle: "Resume"
            ) {
                activeWorkoutSession = active
            }
        } else if workoutViewModel.templates.isEmpty {
            EmptyWorkoutsView(status: workoutViewModel.libraryStatus) {
                creatingWorkout = true
            } retry: {
                Task { await refresh() }
            }
        } else if rotation != nil && nextWorkout == nil {
            trainingCard(
                heading: "Rotation", title: "Workout unavailable",
                detail: "Choose another workout or update your rotation.",
                actionTitle: "Update rotation", icon: "arrow.triangle.2.circlepath"
            ) { editingRotation = true }
        } else if let template = nextWorkout {
            trainingCard(
                heading: workoutHeading,
                title: template.name, detail: template.summary, actionTitle: "Start workout", shortTitle: "Start"
            ) {
                Task { activeWorkoutSession = await workoutViewModel.startWorkout(template: template) }
            }
        } else {
            let needsSetup = !workoutViewModel.templates.contains(where: \.canStart)
            trainingCard(
                heading: "Workouts", title: needsSetup ? "Finish your workout plan" : "What are you training today?",
                detail: needsSetup ? "Open a saved workout to add exercises." : "Choose from your saved workouts.",
                actionTitle: needsSetup ? "Edit workouts" : "Choose workout",
                icon: "list.bullet"
            ) { onShowWorkouts() }
        }
    }

    private func reloadLocal() {
        rotation = try? WorkoutRotation.load()
        previousWorkoutID = ActiveWorkoutStore.live.recentWorkouts().sessions.first?.workoutTemplateID
    }

    private func publishWidgetCue() {
        HomeWidgetPublisher.noteLibrary(
            ready: workoutViewModel.libraryStatus == .ready,
            suggestionID: suggestionViewModel.suggestion?.workoutTemplateID
        )
    }

    private var ready: [WorkoutTemplate] {
        workoutViewModel.templates.filter { $0.archivedAt == nil && $0.canStart }
    }

    private var suggested: WorkoutTemplate? {
        guard workoutViewModel.libraryStatus == .ready, let suggestion = suggestionViewModel.suggestion else {
            return nil
        }
        return ready.first { $0.id == suggestion.workoutTemplateID }
    }

    private var nextWorkout: WorkoutTemplate? {
        if let rotation { return ready.first { $0.id == rotation.next?.templateID } }
        return suggested ?? ready.first
    }

    private var workoutHeading: String {
        if let rotation, let index = rotation.steps.firstIndex(where: { $0.id == rotation.nextID }) {
            return "Up next · \(index + 1) of \(rotation.steps.count)"
        }
        return suggested == nil ? "Saved workout" : "Suggested"
    }

    private func trainingCard(
        heading: String, title: String, detail: String?, actionTitle: String,
        shortTitle: String? = nil, icon: String = "play.fill", action: @escaping () -> Void
    ) -> some View {
        let headingLabel = Text(heading)
        let choose = Button(action: onShowWorkouts) {
            Text("Choose another")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        let description = VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(FitnessPalette.ink)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
        }
        let button = Button(action: action) {
            Label(shortTitle ?? actionTitle, systemImage: icon)
                .font(.headline)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FitnessFilledButtonStyle())
        .accessibilityLabel(actionTitle)
        .accessibilityHint(title)

        return VStack(alignment: .leading, spacing: 6) {
            Group {
                if workoutViewModel.activeSession == nil && !ready.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            headingLabel
                            Spacer(minLength: 12)
                            choose
                        }
                        .padding(.top, -9)
                        .padding(.bottom, -3)
                        VStack(alignment: .leading, spacing: 0) {
                            headingLabel
                            choose
                        }
                    }
                } else {
                    headingLabel
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(FitnessPalette.accent)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    description
                    Spacer(minLength: 12)
                    button
                }
                VStack(alignment: .leading, spacing: 12) {
                    description
                    button
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private var journalActions: some View {
        DisclosureGroup {
            VStack(spacing: 0) {
                ForEach(ActivityKind.allCases) { kind in
                    Button {
                        activityViewModel.errorMessage = nil
                        presentedKind = kind
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: kind.systemImage)
                                .font(.title3)
                                .foregroundStyle(FitnessPalette.accent)
                                .frame(width: 30)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(FitnessPalette.ink)
                                Text(kind.detail)
                                    .font(.subheadline)
                                    .foregroundStyle(FitnessPalette.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(FitnessPalette.muted)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Log \(kind.title.lowercased())")
                    .accessibilityHint(kind.detail)
                    if kind != ActivityKind.allCases.last {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
            .padding(.top, 8)
        } label: {
            Label("Log rest or other movement", systemImage: "square.and.pencil")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(FitnessPalette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .tint(FitnessPalette.muted)
    }

    private func pinnedRoutine(_ routine: Routine) -> some View {
        let active = routines.active(for: routine)
        return Button {
            presentedRoutine = routines.start(routine: routine)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Pinned routine", systemImage: "pin.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FitnessPalette.accent)
                    Text(routine.name)
                        .font(.headline)
                        .foregroundStyle(FitnessPalette.ink)
                    Text(active.map { "\($0.completedItemCount) of \($0.items.count) complete" } ?? routine.itemCountLabel)
                        .font(.subheadline)
                        .foregroundStyle(FitnessPalette.muted)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text(active == nil ? "Start" : "Resume")
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FitnessPalette.accent)
            }
            .padding(18)
            .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Unpin from Home", systemImage: "pin.slash") { routines.togglePin(routine) }
        }
    }

    private func refresh() async {
        reloadLocal()
        await ActiveWorkoutStore.live.refreshRecentWorkouts()
        reloadLocal()
        await routines.load()
        await workoutViewModel.load()
        await suggestionViewModel.load()
        publishWidgetCue()
    }
}

private struct ActivityFormView: View {
    @ObservedObject var viewModel: ActivitiesViewModel
    let onSaved: () async -> Void
    @State private var draft: ActivityDraft
    @State private var validationMessage: String?

    @Environment(\.dismiss) private var dismiss

    init(
        kind: ActivityKind,
        viewModel: ActivitiesViewModel,
        onSaved: @escaping () async -> Void
    ) {
        self.viewModel = viewModel
        self.onSaved = onSaved
        _draft = State(initialValue: ActivityDraft(kind: kind))
    }

    var body: some View {
        Form {
            if let message = validationMessage ?? viewModel.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            Section {
                if draft.kind == .restDay {
                    DatePicker("Date", selection: $draft.startedAt, displayedComponents: [.date])
                } else {
                    DatePicker("Started", selection: $draft.startedAt, displayedComponents: [.date, .hourAndMinute])
                    Toggle("Include end time", isOn: includesEndTime)
                    if draft.endedAt != nil {
                        DatePicker("Ended", selection: endedAt, displayedComponents: [.date, .hourAndMinute])
                    }
                }
            }

            Section("Details") {
                if draft.kind != .restDay {
                    TextField("Muscle groups (optional)", text: $draft.focusTags)
                }
                TextField("Notes (optional)", text: $draft.notes, axis: .vertical)
                    .lineLimit(4...8)
            }
        }
        .navigationTitle("Log \(draft.kind.title.lowercased())")
        .fitnessChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(viewModel.isSaving)
            }
        }
        .interactiveDismissDisabled(viewModel.isSaving)
    }

    private var includesEndTime: Binding<Bool> {
        Binding(
            get: { draft.endedAt != nil },
            set: { isIncluded in
                validationMessage = nil
                draft.endedAt = isIncluded ? draft.startedAt : nil
            }
        )
    }

    private var endedAt: Binding<Date> {
        Binding(
            get: { draft.endedAt ?? draft.startedAt },
            set: { draft.endedAt = $0 }
        )
    }

    private func save() {
        validationMessage = nil

        if let endedAt = draft.endedAt, endedAt < draft.startedAt {
            validationMessage = "End time must be at or after the start time."
            return
        }

        Task {
            if await viewModel.log(draft: draft) {
                await onSaved()
                dismiss()
            }
        }
    }
}

private extension ActivityKind {
    var title: String {
        switch self {
        case .restDay:
            "Rest day"
        case .basketball:
            "Basketball"
        case .recovery:
            "Recovery"
        case .other:
            "Other movement"
        }
    }

    var detail: String {
        switch self {
        case .restDay: "A day off training"
        case .basketball: "Practice or a game"
        case .recovery: "Stretching or mobility work"
        case .other: "A walk, bike ride or another sport"
        }
    }

    var systemImage: String {
        switch self {
        case .restDay:
            "moon.zzz.fill"
        case .basketball:
            "basketball.fill"
        case .recovery:
            "heart.fill"
        case .other:
            "figure.mixed.cardio"
        }
    }
}
