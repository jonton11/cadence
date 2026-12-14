import SwiftUI

struct ExercisesView: View {
    @StateObject private var viewModel = ExercisesViewModel()
    @State private var editor: EditorDestination<Exercise>?
    let onShowWorkouts: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = viewModel.errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                        Button("Try again") { Task { await viewModel.loadExercises() } }
                    }
                } else if viewModel.exercises.isEmpty && !viewModel.isLoading {
                    SetupCard(
                        icon: "dumbbell.fill",
                        title: "Add your first exercise",
                        detail: "Start with a movement you do, like a squat or push-up. You can reuse it in any workout.",
                        actionTitle: "Add exercise",
                        action: addExercise
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                if !viewModel.exercises.isEmpty {
                    let showLoadTypes = viewModel.exercises.showsLoadTypes
                    Section {
                        ForEach(viewModel.exercises) { exercise in
                            Button {
                                editor = .edit(exercise)
                            } label: {
                                ExerciseRowLabel(exercise: exercise, showLoadTypes: showLoadTypes)
                            }
                        }
                    }
                    if viewModel.exercises.count == 1 {
                        Button(action: onShowWorkouts) {
                            Label("Use in Workouts", systemImage: "arrow.right.circle")
                        }
                    }
                }
            }
            .overlay {
                if viewModel.isLoading && viewModel.exercises.isEmpty { ProgressView() }
            }
            .navigationTitle("Exercises")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .toolbar {
                if !viewModel.exercises.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add", action: addExercise).accessibilityLabel("Add exercise")
                    }
                }
            }
            .task { await viewModel.loadExercises() }
            .refreshable { await viewModel.loadExercises() }
            .sheet(item: $editor) { destination in
                ExerciseFormView(exercise: destination.record) { form in
                    await viewModel.save(form: form, exercise: destination.record)
                }
            }
        }
    }

    private func addExercise() {
        editor = .create
    }
}

extension Collection where Element == Exercise {
    var showsLoadTypes: Bool {
        guard let unit = first?.loadType, unit == .lb || unit == .kg else { return true }
        return contains { $0.loadType != unit }
    }
}

struct ExerciseRowLabel: View {
    let exercise: Exercise
    let showLoadTypes: Bool

    var body: some View {
        let detail = showLoadTypes
            ? exercise.loadType.detail(muscleGroup: exercise.primaryMuscleGroup)
            : exercise.primaryMuscleGroup
        VStack(alignment: .leading, spacing: 4) {
            Text(exercise.name)
                .font(.headline)
                .foregroundStyle(FitnessPalette.ink)
            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
        }
    }
}
