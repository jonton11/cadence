import SwiftUI

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var library = LibrarySync.shared
    @StateObject private var workoutViewModel: WorkoutTemplatesViewModel
    @StateObject private var suggestionViewModel: WorkoutSuggestionViewModel
    @State private var presentedKind: ActivityKind?
    @State private var creatingWorkout = false
    @State private var activeWorkoutSession: WorkoutSession?
    @State private var rotation: WorkoutRotation?
    @State private var editingRotation = false
    @AppStorage("today.layout") private var layoutData = Data()
    @State private var editingLayout = false
    @State private var previousWorkoutID: UUID?
    @EnvironmentObject private var routines: RoutinesViewModel
    @EnvironmentObject private var widgetRouter: HomeWidgetRouter
    @State private var daily: DailyRoute?
    @State private var health = TodayHealth()
    @EnvironmentObject private var activities: ActivityJournal
    @State private var backdatedEntry: ActivityJournal.Entry?
    @State private var reviewedRoutine: RoutineSession?
    @State private var reviewedActivity: ActivityJournal.Entry?
    @State private var repeatPlan: WorkoutTemplate?
    @State private var reviewedWorkout: WorkoutSession?
    @State private var completedWorkouts: [WorkoutSession] = []
    @State private var date = Date.now
    @State private var nutrition: TodayNutrition?
    private let nutritionEnabled: Bool
    private let healthEnabled: Bool
    private let onShowWorkouts: () -> Void

    init(
        workoutViewModel: WorkoutTemplatesViewModel = WorkoutTemplatesViewModel(),
        suggestionViewModel: WorkoutSuggestionViewModel = WorkoutSuggestionViewModel(),
        healthEnabled: Bool = false,
        nutritionEnabled: Bool = false,
        onShowWorkouts: @escaping () -> Void = {}
    ) {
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
                    if let backdatedEntry {
                        Label("\(backdatedEntry.kind.title) saved for \(backdatedEntry.date.formatted(date: .abbreviated, time: .omitted))",
                              systemImage: "checkmark.circle")
                            .foregroundStyle(FitnessPalette.accent).font(.subheadline)
                    }
                    ForEach(visibleCards, id: \.self) { card in
                        todayCard(card)
                    }
                    otherResults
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
            .onChange(of: activities.entries.map(\.id)) { old, new in
                guard let day = activities.entries.first(where: { $0.oura == nil && $0.pending && !old.contains($0.id) }),
                      !Calendar.current.isDateInToday(day.date) else { return }
                backdatedEntry = day
            }
            .task(id: backdatedEntry) {
                guard backdatedEntry != nil else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { backdatedEntry = nil }
            }
            .refreshable {
                date = .now
                async let retry: Void = activities.sync()
                async let recent: Void = activities.refreshRecent()
                await refresh()
                _ = await (retry, recent)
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
            .onChange(of: library.revision) { _, _ in workoutViewModel.reloadLibrary() }
            .onChange(of: widgetRouter.refreshToken) { _, _ in
                reloadLocal()
                workoutViewModel.refreshActiveSession()
            }
            .sheet(item: $daily) { route in
                DailySheet(viewModel: routines, route: route)
            }
            .sheet(item: $reviewedRoutine) { session in
                NavigationStack {
                    RoutineHistoryDetailView(routines: routines, session: session, recent: routines.recent)
                        .toolbar { Button("Close") { reviewedRoutine = nil } }
                }
            }
            .sheet(item: $reviewedActivity) { entry in
                NavigationStack {
                    List {
                        Text(entry.date.formatted(date: .long, time: entry.kind == .restDay ? .omitted : .shortened))
                        if let workout = entry.oura { OuraDetails(workout: workout) }
                        if let notes = entry.notes { Text(notes) }
                        if let tags = entry.focusTags, !tags.isEmpty { Text(tags.joined(separator: ", ")) }
                    }
                    .navigationTitle(entry.title)
                    .toolbar { Button("Close") { reviewedActivity = nil } }
                }
            }
            .sheet(item: $reviewedWorkout, onDismiss: {
                guard let plan = repeatPlan else { return }
                repeatPlan = nil
                Task { activeWorkoutSession = await workoutViewModel.startWorkout(template: plan) }
            }) { session in
                NavigationStack {
                    WorkoutResult(session: session, plans: ready, canRepeat: workoutViewModel.activeSession == nil) {
                        repeatPlan = $0
                    }
                        .toolbar { Button("Close") { reviewedWorkout = nil } }
                }
            }
            .sheet(isPresented: $editingLayout) {
                TodayLayoutEditor(data: $layoutData)
            }
            .sheet(isPresented: $editingRotation, onDismiss: reloadLocal) {
                RotationEditor(rotation: rotation, templates: ready, previous: previousWorkoutID)
            }
            .sheet(isPresented: $creatingWorkout) {
                WorkoutTemplateFormView(template: nil, viewModel: workoutViewModel)
            }
            .sheet(item: $presentedKind) { kind in
                NavigationStack {
                    ActivityFormView(kind: kind)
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

    private var todayWorkouts: [WorkoutSession] {
        completedWorkouts.finished(on: date)
    }

    @ViewBuilder
    private var otherResults: some View {
        let pinned = routines.pinned
        let onCard = visibleCards.contains(.pinnedRoutine) ? pinned.flatMap {
            routines.active(for: $0) == nil ? routines.latestToday($0)?.id : nil
        } : nil
        let others = routines.recent.filter { session in
            guard session.id != onCard, let end = session.completedAt?.workoutHistoryDate else { return false }
            return Calendar.current.isDate(end, inSameDayAs: date)
        }
        if !others.isEmpty {
            resultCard("Routines", icon: "calendar") {
                ForEach(others) { session in
                    CompletedRow(title: routines.displayName(for: session), detail: session.resultSummary) {
                        reviewedRoutine = session
                    }
                }
            }
        }
        let entries = activities.movements(excluding: completedWorkouts).filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
        if !entries.isEmpty {
            resultCard("Rest & movement", icon: "figure.walk") {
                ForEach(entries) { day in
                    CompletedRow(title: day.title, detail: day.oura?.summary ?? day.notes) { reviewedActivity = day }
                    if day.pending {
                        Text(activities.needsAttention ? "Saved on iPhone · Sync needs attention" : "Saved on iPhone · Sync pending")
                            .font(.caption).foregroundStyle(FitnessPalette.muted)
                    }
                }
            }
        }
    }

    private func resultCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold)).foregroundStyle(FitnessPalette.accent)
            content()
        }
        .padding(18)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private var finishedTraining: some View {
        resultCard("Workout", icon: "dumbbell.fill") {
            ForEach(todayWorkouts) { session in
                CompletedRow(title: session.workoutTemplateName, detail: session.historySummary) {
                    reviewedWorkout = session
                }
            }
            if workoutViewModel.activeSession == nil {
                Divider()
                if let next = nextWorkout, !todayWorkouts.contains(where: { $0.workoutTemplateID == next.id }) || rotation != nil {
                    HStack {
                        Button("Up next · \(next.name)") { widgetRouter.presentation = .review(next.id) }
                            .buttonStyle(.plain).frame(minHeight: 44, alignment: .leading)
                        Spacer()
                        Button("Start") {
                            Task { activeWorkoutSession = await workoutViewModel.startWorkout(template: next) }
                        }.disabled(workoutViewModel.startingTemplateID != nil).fontWeight(.semibold)
                    }.font(.subheadline)
                } else {
                    Button("Choose another", action: onShowWorkouts).frame(minHeight: 44)
                }
            }
        }
    }

    private var dateHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Today")
                    .font(.largeTitle.bold())
                    .foregroundStyle(FitnessPalette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !ready.isEmpty || rotation != nil {
                    Button { editingRotation = true } label: {
                        Label("Split", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                }
                Button { editingLayout = true } label: {
                    Label("Edit Today", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)
        }
    }

    private var visibleCards: [TodayLayout.Card] {
        TodayLayout(data: layoutData).visibleCards(
            healthEnabled: healthEnabled, nutritionEnabled: nutritionEnabled,
            hasPin: routines.pinned != nil, hasActiveWorkout: workoutViewModel.activeSession != nil
        )
    }

    @ViewBuilder
    private func todayCard(_ card: TodayLayout.Card) -> some View {
        switch card {
        case .health:
            TodayHealthTiles(health: health, day: date)
        case .nutrition:
            if let nutrition { NutritionCard(nutrition: nutrition) }
        case .pinnedRoutine:
            if let routine = routines.pinned {
                pinnedRoutine(routine)
                if let error = routines.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(FitnessPalette.danger)
                }
            }
        case .workout:
            if !todayWorkouts.isEmpty { finishedTraining }
            if todayWorkouts.isEmpty || workoutViewModel.activeSession != nil { training }
            if let message = workoutViewModel.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(FitnessPalette.danger)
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
                heading: "Split", title: "Workout unavailable",
                detail: "Choose another workout or update your split.",
                actionTitle: "Edit split", icon: "arrow.triangle.2.circlepath"
            ) { editingRotation = true }
        } else if let template = nextWorkout {
            trainingCard(
                heading: workoutHeading,
                title: template.name, detail: template.summary, actionTitle: "Start workout", shortTitle: "Start",
                previewID: template.id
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
        completedWorkouts = ActiveWorkoutStore.live.recentWorkouts().sessions
        previousWorkoutID = completedWorkouts.first?.workoutTemplateID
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
        shortTitle: String? = nil, icon: String = "play.fill",
        previewID: UUID? = nil, action: @escaping () -> Void
    ) -> some View {
        let headingLabel = Text(heading)
        let choose = Button(action: onShowWorkouts) {
            Text("Choose another")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        let summary = VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(FitnessPalette.ink)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
        }
        let description = Group {
            if let previewID {
                Button { widgetRouter.presentation = .review(previewID) } label: {
                    summary
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Preview workout")
            } else {
                summary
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
                ForEach(ActivityKind.manualChoices) { kind in
                    Button {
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
                    if kind != ActivityKind.manualChoices.last {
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
        resultCard("Dailies", icon: "calendar") {
            DailyRoutineRow(viewModel: routines, routine: routine, route: $daily)
        }
        .contextMenu {
            Button("Remove from Today", systemImage: "calendar.badge.minus") { routines.togglePin(routine) }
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

struct ActivityFormView: View {
    @EnvironmentObject private var activities: ActivityJournal
    @State private var draft: ActivityDraft
    @State private var validationMessage: String?

    @Environment(\.dismiss) private var dismiss

    init(kind: ActivityKind, date: Date = .now) {
        _draft = State(initialValue: ActivityDraft(kind: kind, startedAt: date))
    }

    var body: some View {
        Form {
            if let message = validationMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            Section {
                if draft.kind == .restDay {
                    DatePicker("Date", selection: $draft.startedAt, in: ...Date.now, displayedComponents: [.date])
                    Text("Marks the day complete and keeps your next workout in place.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
            }
        }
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

        validationMessage = activities.record(draft)
        if validationMessage == nil { dismiss() }
    }
}

extension ActivityKind {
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
        default:
            rawValue.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    var detail: String {
        switch self {
        case .restDay: "A day off training"
        case .basketball: "Practice or a game"
        case .recovery: "Stretching or mobility work"
        default: "A walk, bike ride or another sport"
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
        default:
            "figure.mixed.cardio"
        }
    }
}
