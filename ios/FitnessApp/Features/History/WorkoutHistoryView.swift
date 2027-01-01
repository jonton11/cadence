import SwiftUI

struct WorkoutHistoryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = WorkoutHistoryViewModel()
    @EnvironmentObject private var activities: ActivityJournal

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = viewModel.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                } else if viewModel.isOffline {
                    Label("Offline · Showing workouts saved on this iPhone", systemImage: "icloud.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let state = viewModel.cancellationSyncState {
                    Label(
                        state == .needsAttention ? "Workout cancellation needs attention" : "Workout cancellation pending",
                        systemImage: state.systemImage
                    )
                    .foregroundStyle(state == .needsAttention ? .red : .orange)
                }

                Section {
                    if activities.readFailed {
                        Label("Couldn’t open saved entries", systemImage: "exclamationmark.triangle")
                    } else if let latest = activities.movements(excluding: viewModel.entries.map(\.session)).first {
                        NavigationLink {
                            MovementHistoryView(sessions: viewModel.entries.map(\.session))
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Rest & movement").font(.headline)
                                    Text(latest.date.formatted(date: .long, time: .omitted))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: latest.kind.systemImage).foregroundStyle(FitnessPalette.accent)
                            }
                        }
                    }
                    NavigationLink {
                        RoutineHistoryView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Routine History")
                                    .font(.headline)
                                Text("Completed routines")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "checklist.checked")
                                .foregroundStyle(FitnessPalette.accent)
                        }
                    }
                }

                ForEach(viewModel.entries) { entry in
                    NavigationLink {
                        WorkoutHistoryDetailView(entry: entry, sessions: viewModel.entries.map(\.session))
                    } label: {
                        WorkoutHistoryRow(entry: entry)
                    }
                }

                if viewModel.canLoadMore {
                    Button {
                        Task {
                            await viewModel.loadMore()
                        }
                    } label: {
                        if viewModel.isLoadingMore {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Text("Load More")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(viewModel.isLoadingMore)
                }
            }
            .overlay {
                if activities.entries.isEmpty && !activities.readFailed && viewModel.isLoading && viewModel.entries.isEmpty && viewModel.cancellationSyncState == nil {
                    ProgressView()
                } else if activities.entries.isEmpty && !activities.readFailed && !viewModel.isLoading &&
                            viewModel.entries.isEmpty &&
                            viewModel.cancellationSyncState == nil &&
                            viewModel.errorMessage == nil && !viewModel.isOffline {
                    ContentUnavailableView(
                        "No Workouts Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Completed workouts will appear here.")
                    )
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .refreshable {
                await viewModel.load()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await viewModel.load()
            }
        }
    }
}

private struct WorkoutHistoryRow: View {
    let entry: WorkoutHistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.session.workoutTemplateName)
                    .font(.headline)

                Spacer()

                if let syncState = entry.syncState {
                    Label(syncState.label, systemImage: syncState.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(syncState == .needsAttention ? .red : .orange)
                }
            }

            Text(entry.session.startedAt.historyDateLabel)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(entry.session.historySummary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct MovementHistoryView: View {
    @EnvironmentObject private var activities: ActivityJournal
    let sessions: [WorkoutSession]

    var body: some View {
        List(activities.movements(excluding: sessions)) { day in
            VStack(alignment: .leading, spacing: 5) {
                Label(day.title, systemImage: day.kind.systemImage)
                Text(day.date.formatted(date: .long, time: day.oura == nil ? .omitted : .shortened))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let workout = day.oura {
                    Text(workout.summary).font(.subheadline).foregroundStyle(.secondary)
                }
                if let notes = day.notes { Text(notes) }
                if day.pending {
                    Text(activities.needsAttention ? "Sync needs attention" : "Saved on iPhone · Sync pending")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Rest & movement")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await activities.sync() }
    }
}

struct OuraDetails: View {
    let workout: OuraWorkout

    var body: some View {
        Section("Oura") {
            LabeledContent("Duration", value: "\((workout.durationSeconds / 60).rounded().formatted()) min")
            if let bpm = workout.averageBPM {
                LabeledContent("Average heart rate", value: "\(bpm.rounded().formatted()) bpm")
            }
            if let kcal = workout.activeKcal {
                LabeledContent("Active energy", value: "\(kcal.rounded().formatted()) kcal")
            }
            if let meters = workout.distanceM, meters > 0 {
                LabeledContent("Distance", value: Measurement(value: meters, unit: UnitLength.meters)
                    .formatted(.measurement(width: .abbreviated, usage: .road)))
            }
        }
    }
}

struct WorkoutHistoryDetailView: View {
    @EnvironmentObject private var activities: ActivityJournal
    let entry: WorkoutHistoryEntry
    var sessions: [WorkoutSession] = []

    var body: some View {
        List {
            Section {
                LabeledContent("Started", value: entry.session.startedAt.historyDateLabel)

                if let completedAt = entry.session.completedAt {
                    LabeledContent("Completed", value: completedAt.historyDateLabel)
                }

                if let syncState = entry.syncState {
                    Label(syncState.detailLabel, systemImage: syncState.systemImage)
                        .foregroundStyle(syncState == .needsAttention ? .red : .orange)
                }
            }

            if let context = activities.strengthContext(for: entry.session, in: sessions), let workout = context.oura {
                OuraDetails(workout: workout)
                if let notes = context.notes { Text(notes) }
                if let tags = context.focusTags, !tags.isEmpty { Text(tags.joined(separator: ", ")) }
                if context.pending {
                    Text(activities.needsAttention ? "Oura sync needs attention" : "Oura saved on iPhone · Sync pending")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            ForEach(entry.session.exercises.sorted { $0.position < $1.position }) { exercise in
                Section {
                    ForEach(exercise.workoutSessionSets.sorted { $0.position < $1.position }) { set in
                        WorkoutHistorySetRow(
                            set: set, number: exercise.setNumber(for: set), loadType: exercise.selectedExercise.loadType
                        )
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.selectedExercise.name)
                        if exercise.label != exercise.selectedExercise.name {
                            Text("Planned as \(exercise.label)").font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle(entry.session.workoutTemplateName)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WorkoutHistorySetRow: View {
    let set: WorkoutSessionSet
    let number: Int
    let loadType: LoadType

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: set.completionState.systemImage)
                .foregroundStyle(set.completionState.tint)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(set.setType == .warmup ? "Warm-up \(number)" : "Set \(number)")
                    .font(.body.weight(.medium))
                Text("Target \(set.targetRepMin)-\(set.targetRepMax) reps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(resultLabel)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.trailing)
        }
    }

    private var resultLabel: String {
        guard set.completionState.isPerformed,
              let actualReps = set.actualReps else {
            return set.completionState.label
        }

        guard let actualLoadValue = set.actualLoadValue else {
            return "\(actualReps) reps"
        }

        let unit = loadType.historyUnitLabel
        return "\(actualReps) x \(actualLoadValue.formatted())\(unit.isEmpty ? "" : " \(unit)")"
    }
}

private extension WorkoutHistoryEntry.SyncState {
    var label: String {
        switch self {
        case .pending:
            "Pending"
        case .needsAttention:
            "Sync issue"
        }
    }

    var detailLabel: String {
        switch self {
        case .pending:
            "Waiting to sync"
        case .needsAttention:
            "Sync needs attention"
        }
    }

    var systemImage: String {
        switch self {
        case .pending:
            "arrow.triangle.2.circlepath"
        case .needsAttention:
            "exclamationmark.triangle.fill"
        }
    }
}

private extension WorkoutSessionSetCompletionState {
    var label: String {
        switch self {
        case .pending:
            "Pending"
        case .completed:
            "Completed"
        case .attemptedButTargetNotMet:
            "Target not met"
        case .notPerformed:
            "Not performed"
        }
    }

    var systemImage: String {
        switch self {
        case .completed:
            "checkmark.circle.fill"
        case .attemptedButTargetNotMet:
            "exclamationmark.circle.fill"
        case .notPerformed:
            "minus.circle"
        case .pending:
            "circle"
        }
    }

    var tint: Color {
        switch self {
        case .completed:
            FitnessPalette.accent
        case .attemptedButTargetNotMet:
            .orange
        case .notPerformed, .pending:
            .secondary
        }
    }
}

private extension LoadType {
    var historyUnitLabel: String {
        switch self {
        case .lb:
            "lb"
        case .kg:
            "kg"
        case .machineStack:
            "stack"
        case .plateCount:
            "plates"
        case .bodyweight:
            "bodyweight"
        case .bodyweightPlusAdded:
            "added"
        case .assisted:
            "assisted"
        case .none:
            ""
        }
    }
}

extension WorkoutSession {
    var historySummary: String {
        let completedSets = exercises
            .flatMap(\.workoutSessionSets)
            .filter { $0.completionState.isPerformed }
            .count
        let exerciseCount = exercises.count
        let exerciseLabel = exerciseCount == 1 ? "exercise" : "exercises"
        let setLabel = completedSets == 1 ? "set" : "sets"

        return "\(exerciseCount) \(exerciseLabel) · \(completedSets) \(setLabel) logged"
    }
}

private extension String {
    var historyDateLabel: String {
        guard let date = workoutHistoryDate else {
            return "Unknown date"
        }

        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct CompletionCheckmark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.title2)
            .foregroundStyle(FitnessPalette.accent)
    }
}

struct CompletedRow: View {
    let title: String
    let detail: String?
    let review: () -> Void

    var body: some View {
        Button(action: review) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(FitnessPalette.ink)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.subheadline).foregroundStyle(FitnessPalette.muted)
                    }
                }
                Spacer(minLength: 0)
                CompletionCheckmark().accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue("Completed")
        .accessibilityHint("Review results")
    }
}

struct WorkoutResult: View {
    let session: WorkoutSession
    let plans: [WorkoutTemplate]
    let canRepeat: Bool
    let repeatPlan: (WorkoutTemplate) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WorkoutHistoryDetailView(entry: WorkoutHistoryEntry(session: session))
            .safeAreaInset(edge: .bottom) {
                if canRepeat, let plan = plans.first(where: { $0.id == session.workoutTemplateID && $0.canStart }) {
                    SessionFinishButton(title: "Repeat") {
                        repeatPlan(plan)
                        dismiss()
                    }
                }
            }
    }
}
