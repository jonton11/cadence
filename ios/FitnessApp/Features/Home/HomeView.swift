import SwiftUI

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var activityViewModel: ActivitiesViewModel
    @StateObject private var workoutViewModel: WorkoutTemplatesViewModel
    @StateObject private var suggestionViewModel: WorkoutSuggestionViewModel
    @State private var presentedKind: ActivityKind?
    @State private var isChoosingActivity = false
    @State private var activeWorkoutSession: WorkoutSession?
    private let onShowHistory: () -> Void

    init(
        activityViewModel: ActivitiesViewModel = ActivitiesViewModel(),
        workoutViewModel: WorkoutTemplatesViewModel = WorkoutTemplatesViewModel(),
        suggestionViewModel: WorkoutSuggestionViewModel = WorkoutSuggestionViewModel(),
        onShowHistory: @escaping () -> Void = {}
    ) {
        _activityViewModel = StateObject(wrappedValue: activityViewModel)
        _workoutViewModel = StateObject(wrappedValue: workoutViewModel)
        _suggestionViewModel = StateObject(wrappedValue: suggestionViewModel)
        self.onShowHistory = onShowHistory
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    dateHeader
                    readinessHeader
                    errorRows
                    heroCard
                    quickActions
                    recentActivitySection
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(FitnessPalette.canvas)
            .overlay {
                if activityViewModel.isLoading && activityViewModel.activities.isEmpty {
                    ProgressView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await refresh()
            }
            .task {
                await activityViewModel.load()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await workoutViewModel.load()
                await suggestionViewModel.load()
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
        VStack(alignment: .leading, spacing: 2) {
            Text("Today")
                .font(.caption)
                .foregroundStyle(FitnessPalette.muted)
            Text(Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.title3)
                .foregroundStyle(FitnessPalette.ink)
        }
    }

    private var readinessHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(workoutViewModel.activeSession == nil ? "Ready to train?" : "Workout in progress")
                .font(.title.weight(.semibold))
                .foregroundStyle(FitnessPalette.ink)
            Text(workoutViewModel.activeSession == nil ? "Next up in your program." : "Resume the session already underway.")
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)
        }
    }

    @ViewBuilder
    private var errorRows: some View {
        if let errorMessage = activityViewModel.errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle")
                .foregroundStyle(FitnessPalette.danger)
        }

        if let errorMessage = workoutViewModel.errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle")
                .foregroundStyle(FitnessPalette.danger)
        }

        if let errorMessage = suggestionViewModel.errorMessage, suggestionViewModel.suggestion == nil {
            Label(errorMessage, systemImage: "exclamationmark.triangle")
                .foregroundStyle(FitnessPalette.danger)
        }
    }

    @ViewBuilder
    private var heroCard: some View {
        if let activeSession = workoutViewModel.activeSession {
            sessionCard(
                kicker: "Active workout",
                title: activeSession.workoutTemplateName,
                detail: "Session already started",
                actionTitle: "Resume",
                systemImage: "play.fill"
            ) {
                activeWorkoutSession = activeSession
            }
        } else if suggestionViewModel.isLoading && suggestionViewModel.suggestion == nil {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else if let suggestion = suggestionViewModel.suggestion {
            sessionCard(
                kicker: "Suggested workout",
                title: suggestion.workoutTemplateName,
                detail: suggestionDetail(suggestion),
                actionTitle: "Start",
                systemImage: "play.fill"
            ) {
                startSuggestedWorkout(suggestion)
            }
            .disabled(
                suggestedTemplate(for: suggestion) == nil ||
                    workoutViewModel.startingTemplateID != nil
            )
        } else if suggestionViewModel.errorMessage == nil {
            Text("No suggested workout yet.")
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sessionCard(
        kicker: String,
        title: String,
        detail: String,
        actionTitle: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kicker)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(FitnessPalette.muted)

            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "dumbbell")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(FitnessPalette.accent)
                    .frame(width: 40, height: 40)
                    .background(FitnessPalette.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous))

                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(FitnessPalette.ink)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button(action: action) {
                    Label(actionTitle, systemImage: systemImage)
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(FitnessFilledButtonStyle())
            }

            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(FitnessPalette.line, lineWidth: 1)
        }
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            Button {
                isChoosingActivity = true
            } label: {
                actionLabel("Log Activity", systemImage: "square.and.pencil")
            }
            .confirmationDialog("Log Activity", isPresented: $isChoosingActivity, titleVisibility: .visible) {
                ForEach(ActivityKind.allCases) { kind in
                    Button(kind.title) {
                        presentedKind = kind
                    }
                }
            }

            Button(action: onShowHistory) {
                actionLabel("History", systemImage: "clock")
            }
        }
        .buttonStyle(FitnessOutlineButtonStyle())
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(FitnessPalette.muted)
        }
        .font(.subheadline.weight(.medium))
    }

    private var recentActivitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent activity")
                .font(.title3.weight(.semibold))
                .foregroundStyle(FitnessPalette.ink)

            if !activityViewModel.isLoading && activityViewModel.activities.isEmpty {
                Text("No activities logged yet.")
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            } else if !activityViewModel.activities.isEmpty {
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

    private func refresh() async {
        await activityViewModel.load()
        await workoutViewModel.load()
        await suggestionViewModel.load()
    }

    private func suggestedTemplate(for suggestion: WorkoutSuggestion) -> WorkoutTemplate? {
        workoutViewModel.templates.first { $0.id == suggestion.workoutTemplateID }
    }

    private func suggestionDetail(_ suggestion: WorkoutSuggestion) -> String {
        var parts: [String] = []
        if let template = suggestedTemplate(for: suggestion), !template.slots.isEmpty {
            let count = template.slots.count
            parts.append("\(count) \(count == 1 ? "exercise" : "exercises")")
        }
        if !suggestion.focusTags.isEmpty {
            parts.append(suggestion.focusTags.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    private func startSuggestedWorkout(_ suggestion: WorkoutSuggestion) {
        guard let template = suggestedTemplate(for: suggestion) else {
            return
        }

        Task {
            activeWorkoutSession = await workoutViewModel.startWorkout(template: template)
        }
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

            Section("Activity") {
                Picker("Type", selection: $draft.kind) {
                    ForEach(ActivityKind.allCases) { kind in
                        Label(kind.title, systemImage: kind.systemImage)
                            .tag(kind)
                    }
                }

                DatePicker(
                    "Started",
                    selection: $draft.startedAt,
                    displayedComponents: [.date, .hourAndMinute]
                )

                Toggle("Include end time", isOn: includesEndTime)

                if draft.endedAt != nil {
                    DatePicker(
                        "Ended",
                        selection: endedAt,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
            }

            Section("Details") {
                TextField("Focus tags, separated by commas", text: $draft.focusTags)

                TextField("Notes (optional)", text: $draft.notes, axis: .vertical)
                    .lineLimit(4...8)
            }
        }
        .navigationTitle("Log Activity")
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
            "Rest Day"
        case .basketball:
            "Basketball"
        case .recovery:
            "Recovery"
        case .other:
            "Other"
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
        case .basketball:
            Color(red: 0.55, green: 0.38, blue: 0.27)
        case .recovery:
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
