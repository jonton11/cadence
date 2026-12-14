import SwiftUI

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var activityViewModel: ActivitiesViewModel
    @StateObject private var workoutViewModel: WorkoutTemplatesViewModel
    @StateObject private var suggestionViewModel: WorkoutSuggestionViewModel
    @State private var presentedKind: ActivityKind?
    @State private var creatingWorkout = false
    @State private var activeWorkoutSession: WorkoutSession?
    private let onShowWorkouts: () -> Void

    init(
        activityViewModel: ActivitiesViewModel = ActivitiesViewModel(),
        workoutViewModel: WorkoutTemplatesViewModel = WorkoutTemplatesViewModel(),
        suggestionViewModel: WorkoutSuggestionViewModel = WorkoutSuggestionViewModel(),
        onShowWorkouts: @escaping () -> Void = {}
    ) {
        _activityViewModel = StateObject(wrappedValue: activityViewModel)
        _workoutViewModel = StateObject(wrappedValue: workoutViewModel)
        _suggestionViewModel = StateObject(wrappedValue: suggestionViewModel)
        self.onShowWorkouts = onShowWorkouts
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    dateHeader
                    training
                    if let message = workoutViewModel.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(FitnessPalette.danger)
                    }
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
                await refresh()
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await ActiveWorkoutStore.live.refreshRecentWorkouts() }
            }
            .task {
                await activityViewModel.load()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await workoutViewModel.load()
                await suggestionViewModel.load()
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
                    workoutViewModel.refreshActiveSession()
                    Task {
                        await suggestionViewModel.load()
                    }
                }
            }
        }
    }

    private var dateHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Today")
                .font(.largeTitle.bold())
                .foregroundStyle(FitnessPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)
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
        } else if let template = nextWorkout {
            trainingCard(
                heading: workoutViewModel.libraryStatus == .offline ? "Saved on this phone" : "Up next",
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

    private var nextWorkout: WorkoutTemplate? {
        let ready = workoutViewModel.templates.filter(\.canStart)
        if ready.count == 1 { return ready.first }
        guard workoutViewModel.libraryStatus == .ready, let suggestion = suggestionViewModel.suggestion else {
            return nil
        }
        return ready.first { $0.id == suggestion.workoutTemplateID }
    }

    private func trainingCard(
        heading: String, title: String, detail: String, actionTitle: String,
        icon: String = "play.fill", action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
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

    @ViewBuilder
    private var recentActivitySection: some View {
        if let message = activityViewModel.errorMessage, workoutViewModel.libraryStatus == .ready {
            Text(message).font(.footnote).foregroundStyle(FitnessPalette.muted)
        }
        if !activityViewModel.activities.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent entries")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(FitnessPalette.ink)

                VStack(spacing: 0) {
                    ForEach(activityViewModel.activities) { activity in
                        ActivityRow(activity: activity)
                        if activity.id != activityViewModel.activities.last?.id {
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
