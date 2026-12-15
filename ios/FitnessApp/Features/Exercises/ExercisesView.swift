import SwiftUI

struct ExercisesView: View {
    @StateObject private var viewModel = ExercisesViewModel()
    @State private var editor: EditorDestination<Exercise>?
    @State private var muscleGroup = MuscleGroupFilter.all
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
                    let filters = viewModel.exercises.muscleGroupFilters
                    let selection = filters.contains(muscleGroup) ? muscleGroup : .all
                    let exercises = viewModel.exercises.filter(selection.matches)
                    let showLoadTypes = viewModel.exercises.showsLoadTypes
                    Section {
                        if filters.count > 1 {
                            Picker("Muscle group", selection: $muscleGroup) {
                                ForEach(filters, id: \.self) { filter in
                                    Text(filter.title).tag(filter)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        ForEach(exercises) { exercise in
                            Button {
                                editor = .edit(exercise)
                            } label: {
                                ExerciseRowLabel(
                                    exercise: exercise, showLoadTypes: showLoadTypes, muscleGroup: selection
                                )
                            }
                        }
                    }
                    .onChange(of: filters) { _, options in
                        if !options.contains(muscleGroup) { muscleGroup = .all }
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
                    let saved = await viewModel.save(form: form, exercise: destination.record)
                    if saved && destination.record == nil { muscleGroup = .all }
                    return saved
                }
            }
        }
    }

    private func addExercise() {
        editor = .create
    }
}

enum MuscleGroupFilter: Hashable {
    case all
    case group(String)
    case unassigned

    var title: String {
        switch self {
        case .all: "All"
        case .group(let name): name
        case .unassigned: "Unassigned"
        }
    }

    func detail(for exercise: Exercise) -> String {
        switch self {
        case .all: return exercise.primaryMuscleGroup
        case .unassigned: return ""
        case .group(let name):
            let primary = exercise.primaryMuscleGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            return primary.caseInsensitiveCompare(name) == .orderedSame ? "" : "\(name) (secondary)"
        }
    }

    func matches(_ exercise: Exercise) -> Bool {
        switch self {
        case .all: true
        case .group(let name): exercise.muscleGroupNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        case .unassigned: exercise.muscleGroupNames.isEmpty
        }
    }
}

private extension Exercise {
    var muscleGroupNames: [String] {
        ([primaryMuscleGroup] + secondaryMuscleGroups)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

extension Collection where Element == Exercise {
    var muscleGroupFilters: [MuscleGroupFilter] {
        var seen = Set<String>()
        let groups = flatMap(\.muscleGroupNames)
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !groups.isEmpty else { return [.all] }
        var filters: [MuscleGroupFilter] = [.all] + groups.map(MuscleGroupFilter.group)
        if contains(where: MuscleGroupFilter.unassigned.matches) { filters.append(.unassigned) }
        return filters
    }

    var showsLoadTypes: Bool {
        guard let unit = first?.loadType, unit == .lb || unit == .kg else { return true }
        return contains { $0.loadType != unit }
    }
}

struct ExerciseRowLabel: View {
    let exercise: Exercise
    let showLoadTypes: Bool
    var muscleGroup: MuscleGroupFilter = .all

    var body: some View {
        let group = muscleGroup.detail(for: exercise)
        let detail = showLoadTypes ? exercise.loadType.detail(muscleGroup: group) : group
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
