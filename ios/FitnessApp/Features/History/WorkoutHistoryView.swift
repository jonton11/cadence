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
                    } else if let latest = activities.entries.first {
                        NavigationLink {
                            List(activities.entries) { day in
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(day.kind.title, systemImage: day.kind.systemImage)
                                    Text(day.date.formatted(date: .long, time: .omitted))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    if let notes = day.notes { Text(notes) }
                                    if day.pending {
                                        Text(activities.needsAttention ? "Sync needs attention" : "Saved on iPhone · Sync pending")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .navigationTitle("Rest & movement")
                            .refreshable { await activities.sync() }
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
                        WorkoutHistoryDetailView(entry: entry)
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

struct WorkoutHistoryDetailView: View {
    let entry: WorkoutHistoryEntry

    var body: some View {
        WorkoutSheet(session: entry.session, store: .live, onEntry: nil) {
            ResultHeader(session: entry.session, syncState: entry.syncState)
        } actions: { exercise in
            ExerciseCompletion(exercise: exercise)
        }
        .navigationTitle(entry.session.workoutTemplateName)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ResultHeader: View {
    let session: WorkoutSession
    var syncState: WorkoutHistoryEntry.SyncState?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Started \(session.startedAt.historyDateLabel)")
            if let end = session.completedAt { Text("Completed \(end.historyDateLabel)") }
            if let syncState {
                Label(syncState.detailLabel, systemImage: syncState.systemImage)
                    .foregroundStyle(syncState == .needsAttention ? .red : .orange)
            }
        }
        .font(.subheadline)
        .foregroundStyle(FitnessPalette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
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

struct CompletionMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.title2).foregroundStyle(FitnessPalette.accent)
            .accessibilityLabel("Completed")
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
                CompletionMark().accessibilityHidden(true)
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
