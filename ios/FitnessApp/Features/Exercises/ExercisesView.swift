import SwiftUI

struct ExercisesView: View {
    @ObservedObject private var sync = LibrarySync.shared
    @StateObject private var viewModel = ExercisesViewModel()
    @State private var editor: EditorDestination<Exercise>?
    @State private var query = ""
    @State private var muscleGroup = MuscleGroupFilter.all
    let onShowWorkouts: () -> Void

    private var isEmpty: Bool { viewModel.exercises.isEmpty && viewModel.archived.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = viewModel.errorMessage {
                    Section {
                        if isEmpty {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                            Button("Try again") { Task { await viewModel.loadExercises() } }
                        } else {
                            Button(errorMessage + " Retry") { Task { await viewModel.loadExercises() } }
                                .font(.subheadline)
                        }
                    }
                } else if isEmpty && !viewModel.isLoading {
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

                if !viewModel.changes.isEmpty {
                    let attention = viewModel.changes.contains { $0.invalid || $0.conflict != nil }
                    Label(attention ? "Review the marked exercises before syncing." : "Saved on iPhone · Waiting to sync",
                          systemImage: attention ? "exclamationmark.triangle" : "icloud.slash")
                        .font(.subheadline).foregroundStyle(FitnessPalette.muted)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                }

                ForEach(viewModel.changes.filter { $0.archiveOnly == true && $0.conflict != nil }, id: \.id) { change in
                    Button("Retry \(change.exercise.archivedAt == nil ? "restore" : "archive") for \(change.exercise.name)") {
                        viewModel.retryArchive(change)
                    }
                }
                let archived = viewModel.archived.filtered(by: .all, query: query)
                if viewModel.exercises.isEmpty && !viewModel.archived.isEmpty && archived.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                if !viewModel.exercises.isEmpty {
                    let filters = viewModel.exercises.muscleGroupFilters
                    let selection = filters.contains(muscleGroup) ? muscleGroup : .all
                    let exercises = viewModel.exercises.filtered(by: selection, query: query)
                    let showLoadTypes = viewModel.exercises.showsLoadTypes
                    if filters.count > 1 {
                        MuscleTags(filters: filters, selected: selection) { muscleGroup = $0 }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                    }
                    Section {
                        if exercises.isEmpty && archived.isEmpty {
                            ContentUnavailableView.search(text: query)
                        }
                        ForEach(exercises) { exercise in
                            HStack {
                                Button {
                                    editor = .edit(exercise)
                                } label: {
                                    HStack {
                                        if viewModel.changes.contains(where: {
                                            $0.exercise.id == exercise.id && ($0.invalid || $0.conflict != nil)
                                        }) {
                                            Image(systemName: "exclamationmark.triangle").accessibilityLabel("Needs review")
                                        }
                                        ExerciseRowLabel(exercise: exercise, showLoadTypes: showLoadTypes, muscleGroup: selection)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                LibraryMenu(name: exercise.name, archive: { viewModel.setArchived(true, exercise: exercise) }) {
                                    Button("Edit exercise", systemImage: "pencil") { editor = .edit(exercise) }
                                }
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
                ArchiveSection(rows: archived, name: \.name) { viewModel.setArchived(false, exercise: $0) }
            }
            .overlay {
                if viewModel.isLoading && isEmpty { ProgressView() }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an exercise")
            .navigationTitle("Exercises")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .toolbar {
                if !isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add", action: addExercise).accessibilityLabel("Add exercise")
                    }
                }
            }
            .onChange(of: sync.revision) { _, _ in viewModel.reload() }
            .task { await viewModel.loadExercises() }
            .refreshable { await viewModel.loadExercises() }
            .sheet(item: $editor) { destination in
                let conflict = viewModel.changes.first { $0.exercise.id == destination.record?.id }?.conflict
                ExerciseFormView(exercise: destination.record, conflict: conflict) { form in
                    let saved = await viewModel.save(form: form, exercise: destination.record, resolving: conflict)
                    if saved && destination.record == nil {
                        muscleGroup = .all
                        query = ""
                    }
                    return saved
                }
            }
        }
    }

    private func addExercise() {
        editor = .create
    }
}

struct LibraryMenu<Actions: View>: View {
    let name: String
    let archive: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu {
            actions()
            Button("Archive", systemImage: "archivebox", action: archive)
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Options for \(name)")
    }
}

struct ArchiveSection<Row: Identifiable>: View {
    let rows: [Row]
    let name: KeyPath<Row, String>
    let restore: (Row) -> Void
    @State private var expanded = false

    var body: some View {
        if !rows.isEmpty {
            Section {
                DisclosureGroup("Archived", isExpanded: $expanded) {
                    ForEach(rows) { row in
                        HStack {
                            Text(row[keyPath: name])
                            Spacer()
                            Button("Restore") { restore(row) }
                                .buttonStyle(.borderless)
                                .frame(minHeight: 44)
                                .accessibilityLabel("Restore \(row[keyPath: name])")
                        }
                    }
                }
            }
        }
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

    func filtered(by group: MuscleGroupFilter, query: String) -> [Exercise] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter { group.matches($0) && (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term)) }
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

struct MuscleTags: View {
    let filters: [MuscleGroupFilter]
    let selected: MuscleGroupFilter
    let select: (MuscleGroupFilter) -> Void

    var body: some View {
        TagRows {
            ForEach(filters, id: \.self) { filter in
                let active = selected == filter
                Button {
                    select(active ? .all : filter)
                } label: {
                    Text(filter.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(active ? FitnessPalette.accentInk : FitnessPalette.ink)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(active ? FitnessPalette.accent : FitnessPalette.surface, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Muscle group")
    }
}

private struct TagRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(width: proposal.width ?? .infinity, subviews: subviews)
            .reduce(CGSize.zero) { CGSize(width: max($0.width, $1.maxX), height: max($0.height, $1.maxY)) }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y = bottom
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            bottom = max(bottom, frame.maxY)
            x = frame.maxX + 6
            return frame
        }
    }
}
