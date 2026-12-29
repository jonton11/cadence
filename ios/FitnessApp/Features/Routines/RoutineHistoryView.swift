import SwiftUI

struct RoutineHistoryView: View {
    @EnvironmentObject private var routines: RoutinesViewModel
    @StateObject private var viewModel: RoutineHistoryViewModel

    init(viewModel: RoutineHistoryViewModel = RoutineHistoryViewModel()) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    private var entries: [RoutineSession] {
        let synced = Set(viewModel.sessions.map(\.id))
        return (viewModel.sessions + routines.recent.filter { !synced.contains($0.id) })
            .sorted { $0.startedAt > $1.startedAt }
    }

    var body: some View {
        List {
            if let errorMessage = viewModel.errorMessage {
                if entries.isEmpty {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(FitnessPalette.danger)
                } else {
                    Label("Showing routines saved on this iPhone", systemImage: "icloud.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(entries) { session in
                NavigationLink {
                    RoutineHistoryDetailView(routines: routines, session: session, recent: entries)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        if routines.isPending(session.id) {
                            Label("Saved on iPhone · Sync pending", systemImage: "icloud.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(routines.displayName(for: session))
                            .font(.headline)

                        Text(session.startedAt.routineHistoryDateLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text(session.progressLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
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
            if viewModel.isLoading && entries.isEmpty {
                ProgressView()
            } else if !viewModel.isLoading &&
                        entries.isEmpty &&
                        viewModel.errorMessage == nil {
                ContentUnavailableView(
                    "No Routine History",
                    systemImage: "checklist.checked",
                    description: Text("Completed routines will appear here.")
                )
            }
        }
        .navigationTitle("Routine History")
        .fitnessChrome()
        .refreshable {
            await routines.sync()
            await viewModel.load()
        }
        .task {
            await viewModel.load()
        }
    }
}

struct RoutineHistoryDetailView: View {
    @ObservedObject var routines: RoutinesViewModel
    let session: RoutineSession

    let recent: [RoutineSession]

    var body: some View {
        WorkoutSheet(session: session.workout(in: []), store: .live, routineItems: session.items,
                     routineHistory: recent, onEntry: nil) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Started \(session.startedAt.routineHistoryDateLabel)")
                if let completedAt = session.completedAt {
                    Text("Completed \(completedAt.routineHistoryDateLabel)")
                }
            }
            .font(.subheadline)
            .foregroundStyle(FitnessPalette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
        } actions: { exercise in
            ExerciseCompletion(exercise: exercise)
        }
        .navigationTitle(routines.displayName(for: session))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension String {
    var routineHistoryDateLabel: String {
        guard let date = routineHistoryDate else {
            return "Unknown date"
        }

        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var routineHistoryDate: Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = fractionalFormatter.date(from: self) {
            return date
        }

        return ISO8601DateFormatter().date(from: self)
    }
}
