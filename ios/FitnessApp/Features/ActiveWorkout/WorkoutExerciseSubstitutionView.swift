import SwiftUI

struct WorkoutExerciseSubstitutionView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: ActiveWorkoutViewModel
    @State private var muscle = MuscleGroupFilter.all
    @State private var searchText = ""
    @State private var isShowingNewExercise = false
    @State private var exercises: [Exercise] = []
    @State private var isLoading = true
    @State private var libraryUnavailable = false

    var body: some View {
        NavigationStack {
            List {
                if let error = viewModel.errorMessage {
                    Text(error).foregroundStyle(FitnessPalette.danger)
                }
                if !alternatives.isEmpty {
                    Section("Saved alternatives") {
                        ForEach(alternatives) { option in
                            Button {
                                choose(option.exercise, option: option)
                            } label: {
                                choice(option.exercise.name, detail: option.exercise.primaryMuscleGroup)
                            }
                        }
                    }
                }
                if filters.count > 1 {
                    MuscleTags(filters: filters, selected: selection) { muscle = $0 }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
                if !library.isEmpty {
                    Section {
                        ForEach(library) { exercise in
                            Button {
                                choose(TemplateExerciseSummary(
                                    id: exercise.id, name: exercise.name, primaryMuscleGroup: exercise.primaryMuscleGroup,
                                    loadType: exercise.loadType, archivedAt: exercise.archivedAt
                                ))
                            } label: {
                                choice(exercise.name, detail: exercise.primaryMuscleGroup)
                            }
                        }
                    } header: {
                        Text("Your exercises")
                    } footer: {
                        Text("Your choice becomes a saved alternative. The default stays the same.")
                    }
                } else if isLoading && alternatives.isEmpty {
                    ProgressView()
                } else if libraryUnavailable && exercises.isEmpty {
                    Text("Connect to load your exercise library.").foregroundStyle(.secondary)
                } else if selection != .all {
                    Button("Show all muscle groups") { muscle = .all }
                } else if alternatives.isEmpty {
                    if query.isEmpty {
                        Text("No other exercises yet.").foregroundStyle(.secondary)
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                Section {
                    Button { isShowingNewExercise = true } label: {
                        Label("Create exercise", systemImage: "plus")
                    }
                }
            }
            .navigationTitle("Swap exercise")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .searchable(text: $searchText, prompt: "Find an exercise")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                exercises = (try? WorkoutConfigurationStore.live.load()?.exercises) ?? []
                do {
                    let revision = LibrarySync.shared.revision
                    let remote = try await ExerciseAPIClient.live.listExercises()
                    var state = try LibrarySync.shared.snapshot()
                    if revision == LibrarySync.shared.revision {
                        state.refreshExercises(remote)
                        try LibrarySync.shared.commit(state)
                    }
                    exercises = state.exercises
                } catch {
                    libraryUnavailable = true
                }
                isLoading = false
            }
            .sheet(isPresented: $isShowingNewExercise) {
                NewWorkoutSubstituteView(startingLoadValue: nil, progressionIncrement: nil) { id, form, load, increment in
                    let saved = await viewModel.addAndSelectSubstitute(
                        exerciseID: id, form: form, startingLoadValue: load, progressionIncrement: increment
                    )
                    if saved { dismiss() }
                    return saved
                }
            }
        }
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var alternatives: [WorkoutTemplateExerciseOption] {
        viewModel.substitutionOptions(from: exercises).filter { matches($0.exercise.name, group: $0.exercise.primaryMuscleGroup) }
    }

    private var library: [Exercise] {
        viewModel.libraryChoices(from: exercises).filter {
            selection.matches($0) && matches($0.name, group: $0.primaryMuscleGroup)
        }
    }

    private var selection: MuscleGroupFilter { filters.contains(muscle) ? muscle : .all }

    private var filters: [MuscleGroupFilter] {
        let currentID = viewModel.selectedExercise?.selectedExerciseID
        let group = exercises.first { $0.id == currentID }?.primaryMuscleGroup
        return viewModel.libraryChoices(from: exercises).swapFilters(preferred: group)
    }

    private func matches(_ name: String, group: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || group.localizedCaseInsensitiveContains(query)
    }

    private func choice(_ name: String, detail: String) -> some View {
        HStack {
            Text(name).foregroundStyle(FitnessPalette.ink)
            Spacer()
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(FitnessPalette.muted)
            }
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name)
    }

    private func choose(_ exercise: TemplateExerciseSummary, option: WorkoutTemplateExerciseOption? = nil) {
        guard viewModel.queueSwap(to: exercise, option: option) else { return }
        dismiss()
        Task { await viewModel.retryPendingSync() }
    }
}

extension Array where Element == Exercise {
    func swapFilters(preferred: String?) -> [MuscleGroupFilter] {
        var filters = muscleGroupFilters
        if let preferred, let index = filters.firstIndex(where: {
            guard case let .group(name) = $0 else { return false }
            return name.caseInsensitiveCompare(preferred) == .orderedSame
        }) {
            let match = filters.remove(at: index)
            filters.insert(match, at: 1)
        }
        return filters
    }
}

struct NewWorkoutSubstituteView: View {
    let onSave: (UUID, ExerciseFormState, Double?, Double?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var exerciseID = UUID()
    @State private var form = ExerciseFormState()
    @State private var startingLoadValue: String
    @State private var progressionIncrement: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(
        startingLoadValue: Double?,
        progressionIncrement: Double?,
        onSave: @escaping (UUID, ExerciseFormState, Double?, Double?) async -> Bool
    ) {
        self.onSave = onSave
        _startingLoadValue = State(initialValue: startingLoadValue?.formValue ?? "")
        _progressionIncrement = State(initialValue: progressionIncrement?.formValue ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                ExerciseFormFields(form: $form)

                Section("Progression") {
                    TextField("Starting working load", text: $startingLoadValue)
                        .keyboardType(.decimalPad)
                    TextField("Progression increment", text: $progressionIncrement)
                        .keyboardType(.decimalPad)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Substitute")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving" : "Save") {
                        save()
                    }
                    .disabled(isSaving || !form.canSave)
                }
            }
        }
    }

    private func save() {
        let parsedStartingLoadValue: Double?
        let parsedProgressionIncrement: Double?

        do {
            parsedStartingLoadValue = try optionalNumber(startingLoadValue)
            parsedProgressionIncrement = try optionalNumber(progressionIncrement)
        } catch {
            errorMessage = "Enter valid non-negative progression values."
            return
        }

        isSaving = true
        errorMessage = nil
        Task {
            if await onSave(exerciseID, form, parsedStartingLoadValue, parsedProgressionIncrement) {
                dismiss()
            } else {
                errorMessage = "Could not add exercise."
            }
            isSaving = false
        }
    }

    private func optionalNumber(_ value: String) throws -> Double? {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else {
            return nil
        }

        guard let number = Double(trimmedValue), number >= 0 else {
            throw NewWorkoutSubstituteValidationError.invalidNumber
        }

        return number
    }
}

private enum NewWorkoutSubstituteValidationError: Error {
    case invalidNumber
}

private extension Double {
    var formValue: String {
        formatted(.number.precision(.fractionLength(0...2)))
    }
}
