import SwiftUI

struct ExercisesView: View {
    @StateObject private var viewModel = ExercisesViewModel()
    @State private var editingExercise: Exercise?
    @State private var isShowingForm = false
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
                    Section {
                        ForEach(viewModel.exercises) { exercise in
                            Button {
                                editingExercise = exercise
                                isShowingForm = true
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(exercise.name)
                                        .font(.headline)
                                        .foregroundStyle(FitnessPalette.ink)
                                    Text(exercise.loadType.detail(muscleGroup: exercise.primaryMuscleGroup))
                                        .font(.subheadline)
                                        .foregroundStyle(FitnessPalette.muted)
                                }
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
            .sheet(isPresented: $isShowingForm) {
                ExerciseFormView(exercise: editingExercise) { form in
                    await viewModel.save(form: form, exercise: editingExercise)
                }
            }
        }
    }

    private func addExercise() {
        editingExercise = nil
        isShowingForm = true
    }
}
