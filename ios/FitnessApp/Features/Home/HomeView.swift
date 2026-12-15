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
    @State private var recent: [WorkoutSession] = []
    @State private var health = TodayHealth()
    @State private var date = Date.now
    private let healthEnabled: Bool
    private let onShowWorkouts: () -> Void

    init(
        activityViewModel: ActivitiesViewModel = ActivitiesViewModel(),
        workoutViewModel: WorkoutTemplatesViewModel = WorkoutTemplatesViewModel(),
        suggestionViewModel: WorkoutSuggestionViewModel = WorkoutSuggestionViewModel(),
        healthEnabled: Bool = false,
        onShowWorkouts: @escaping () -> Void = {}
    ) {
        _activityViewModel = StateObject(wrappedValue: activityViewModel)
        _workoutViewModel = StateObject(wrappedValue: workoutViewModel)
        _suggestionViewModel = StateObject(wrappedValue: suggestionViewModel)
        self.healthEnabled = healthEnabled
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
                    if healthEnabled { TodayHealthTiles(health: health) }
                    journalActions
                    recentActivitySection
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
            }
            .task(id: healthEnabled && scenePhase == .active ? date : nil) {
                guard healthEnabled, scenePhase == .active else { return }
                let snapshot = await TodayHealth.read()
                if !Task.isCancelled { health = snapshot }
            }
            .onChange(of: healthEnabled) { _, enabled in
                if !enabled { health = TodayHealth() }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                date = .now
                reloadLocal()
                await ActiveWorkoutStore.live.refreshRecentWorkouts()
                reloadLocal()
            }
            .task {
                await activityViewModel.load()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await workoutViewModel.load()
                await suggestionViewModel.load()
            }
            .sheet(isPresented: $editingRotation, onDismiss: reloadLocal) {
                RotationEditor(rotation: rotation, templates: ready, previous: recent.first?.workoutTemplateID)
            }
            .sheet(isPresented: $creatingWorkout) {
                WorkoutTemplateFormView(template: nil, viewModel: workoutViewModel)
            }
            .sheet(item: $presentedKind) { kind in
                NavigationStack {
                    ActivityFormView(kind: kind, viewModel: activityViewModel) {
                        await suggestionViewModel.load()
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
                detail: "Continue where you left off.", actionTitle: "Resume workout"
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
                title: template.name, detail: template.summary, actionTitle: "Start workout"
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
        recent = Array(ActiveWorkoutStore.live.recentWorkouts().sessions.prefix(3))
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
        heading: String, title: String, detail: String, actionTitle: String,
        icon: String = "play.fill", action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(heading)
                Spacer()
                if workoutViewModel.activeSession == nil && !ready.isEmpty {
                    Button("Choose another", action: onShowWorkouts)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(FitnessPalette.accent)
            Text(title)
                .font(.title.bold())
                .foregroundStyle(FitnessPalette.ink)
            Text(detail)
                .foregroundStyle(FitnessPalette.muted)
            Button(action: action) {
                Label(actionTitle, systemImage: icon)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(FitnessFilledButtonStyle())
            .padding(.top, 8)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).stroke(FitnessPalette.line, lineWidth: 1)
        }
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

    private enum Entry: Identifiable {
        case activity(Activity)
        case workout(WorkoutSession)

        var id: UUID {
            switch self {
            case .activity(let activity): activity.id
            case .workout(let session): session.id
            }
        }

        var startedAt: String {
            switch self {
            case .activity(let activity): activity.startedAt
            case .workout(let session): session.startedAt
            }
        }
    }

    @ViewBuilder
    private var recentActivitySection: some View {
        if let message = activityViewModel.errorMessage, workoutViewModel.libraryStatus == .ready {
            Text(message).font(.footnote).foregroundStyle(FitnessPalette.muted)
        }
        let entries = (activityViewModel.activities.map(Entry.activity) + recent.map(Entry.workout))
            .sorted { $0.startedAt > $1.startedAt }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent entries")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(FitnessPalette.ink)

                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        switch entry {
                        case .activity(let activity): ActivityRow(activity: activity)
                        case .workout(let session):
                            HStack(spacing: 8) {
                                Image(systemName: "dumbbell.fill")
                                    .foregroundStyle(FitnessPalette.accent)
                                    .frame(width: 20)
                                Text(session.workoutTemplateName).fontWeight(.semibold)
                                Spacer()
                                Text(session.startedAt.activityDate?.formatted(.dateTime.month(.abbreviated).day()) ?? "")
                                    .font(.caption)
                                    .foregroundStyle(FitnessPalette.muted)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                        if entry.id != entries.last?.id {
                            Rectangle()
                                .fill(FitnessPalette.line)
                                .frame(height: 1)
                                .padding(.leading, 16)
                        }
                    }
                }
                .background(FitnessPalette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(FitnessPalette.line, lineWidth: 1)
                }

                if activityViewModel.canLoadMore {
                    Button {
                        Task {
                            await activityViewModel.loadMore()
                        }
                    } label: {
                        if activityViewModel.isLoadingMore {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 44)
                        } else {
                            Text("Load More")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .buttonStyle(FitnessOutlineButtonStyle())
                    .disabled(activityViewModel.isLoadingMore)
                }
            }
        }
    }

    private func refresh() async {
        reloadLocal()
        await ActiveWorkoutStore.live.refreshRecentWorkouts()
        reloadLocal()
        await activityViewModel.load()
        await workoutViewModel.load()
        await suggestionViewModel.load()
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

private struct ActivityRow: View {
    let activity: Activity

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: activity.kind.systemImage)
                    .font(.subheadline)
                    .foregroundStyle(activity.kind.tint)
                    .frame(width: 20)

                Text(activity.kind.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(FitnessPalette.ink)

                if let duration = activity.durationLabel {
                    Text(duration)
                        .font(.subheadline)
                        .foregroundStyle(FitnessPalette.muted)
                }

                Spacer(minLength: 8)

                Text(activity.journalDate)
                    .font(.caption)
                    .foregroundStyle(FitnessPalette.muted)
            }

            if let detail = activity.journalDetail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(FitnessPalette.muted)
                    .lineLimit(1)
                    .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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

    var tint: Color {
        switch self {
        case .restDay:
            FitnessPalette.muted
        case .basketball, .recovery:
            FitnessPalette.accent
        case .other:
            FitnessPalette.ink
        }
    }
}

private extension Activity {
    var durationLabel: String? {
        guard let start = startedAt.activityDate,
              let endedAt,
              let end = endedAt.activityDate else {
            return nil
        }

        let minutes = max(0, Int((end.timeIntervalSince(start) / 60).rounded()))
        return "\(minutes) min"
    }

    var journalDate: String {
        guard let date = startedAt.activityDate else {
            return startedAt
        }

        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    var journalDetail: String? {
        var parts: [String] = []
        if let notes, !notes.isEmpty {
            parts.append(notes)
        }
        if !focusTags.isEmpty {
            parts.append(focusTags.joined(separator: ", "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private extension String {
    var activityDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = formatter.date(from: self) {
            return date
        }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: self)
    }
}
