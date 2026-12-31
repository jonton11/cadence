import SwiftUI

extension Routine {
    static func draft() -> Routine {
        let now = Date.now.apiTimestamp
        return Routine(id: UUID(), name: "", items: [], createdAt: now, updatedAt: now, lockVersion: 0)
    }

    mutating func add(_ exercise: Exercise) {
        let now = Date.now.apiTimestamp
        items.append(RoutineItem(id: UUID(), position: items.count + 1, exerciseID: exercise.id, exercise: exercise,
                                 targetMode: .completionOnly, createdAt: now, updatedAt: now))
    }
}

extension RoutineItem {
    mutating func changeMode(to mode: RoutineTargetMode) {
        targetMode = mode
        if mode == .completionOnly { sets = nil }
        if mode != .duration { targetDurationSeconds = nil }
        if mode != .reps && mode != .loadOptional { targetReps = nil }
    }
}

private extension RoutineTargetMode {
    var label: String {
        switch self {
        case .completionOnly: "Completion only"
        case .reps: "Reps"
        case .duration: "Duration"
        case .loadOptional: "Optional load"
        }
    }
}

struct RoutineFormView: View {
    @ObservedObject var viewModel: RoutinesViewModel
    let routine: Routine?
    @StateObject private var library = WorkoutTemplatesViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Routine
    @State private var choosingAnother = false
    @State private var exerciseSearch = ""
    @State private var creatingExercise = false
    @State private var error: String?
    @State private var saving = false

    init(viewModel: RoutinesViewModel, routine: Routine?) {
        self.viewModel = viewModel
        self.routine = routine
        _draft = State(initialValue: routine ?? .draft())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Morning mobility", text: $draft.name)
                        .accessibilityLabel("Routine name")
                } header: {
                    Text("Routine name")
                } footer: {
                    if routine != nil {
                        Text("Changes apply next time you start. Logged sets stay as recorded.")
                    }
                }

                ForEach($draft.items) { $item in
                    movement($item)
                }

                if draft.items.isEmpty || choosingAnother {
                    if !library.exercises.isEmpty {
                        ExerciseSelectionSection(exercises: library.exercises, canCancel: !draft.items.isEmpty,
                                                 choosingAnother: $choosingAnother, exerciseSearch: $exerciseSearch, select: select)
                    }
                    Button("Create exercise", systemImage: "plus.circle") { creatingExercise = true }
                } else {
                    Button("Select another exercise", systemImage: "list.bullet") { choosingAnother = true }
                }
                Section {
                    TextField("Routine notes", text: text($draft.notes), axis: .vertical)
                        .lineLimit(1...6)
                }
            }
            .disabled(saving)
            .fitnessChrome()
            .navigationTitle(routine == nil ? "New routine" : "Edit routine")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            error = await viewModel.save(draft, editing: routine)
                            saving = false
                            if error == nil { dismiss() }
                        }
                    }
                    .disabled(saving || draft.items.isEmpty || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .alert("Couldn’t save routine", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
            .task { _ = await library.refreshExercises() }
            .sheet(isPresented: $creatingExercise) {
                ExerciseFormView(exercise: nil) { form in
                    guard let exercise = try? await library.createExercise(form) else { return false }
                    select(exercise)
                    return true
                }
            }
        }
    }

    private func select(_ exercise: Exercise) {
        draft.add(exercise)
        choosingAnother = false
        exerciseSearch = ""
    }

    private func text(_ value: Binding<String?>) -> Binding<String> {
        Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func movement(_ row: Binding<RoutineItem>) -> some View {
        let item = row.wrappedValue
        let mode = item.targetMode
        return Section {
            Picker("Target", selection: Binding(get: { row.wrappedValue.targetMode },
                                                set: { row.wrappedValue.changeMode(to: $0) })) {
                ForEach(RoutineTargetMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if mode != .completionOnly {
                Stepper("Sets  \(item.sets ?? 1)", value: Binding(get: { row.wrappedValue.sets ?? 1 },
                                                                 set: { row.wrappedValue.sets = $0 }),
                        in: 1...max(12, item.sets ?? 1))
                targetField(mode == .duration ? "Seconds" : "Reps",
                            mode == .duration ? row.targetDurationSeconds : row.targetReps)
            }
            TextField("Exercise notes", text: text(row.notesOverride), axis: .vertical)
                .lineLimit(1...4)
        } header: {
            HStack {
                Text(item.exercise.name)
                Spacer()
                Menu {
                    if let i = draft.items.firstIndex(where: { $0.id == item.id }) {
                        if i > 0 {
                            Button("Move up", systemImage: "arrow.up") { draft.items.swapAt(i, i - 1) }
                        }
                        if i + 1 < draft.items.count {
                            Button("Move down", systemImage: "arrow.down") { draft.items.swapAt(i, i + 1) }
                        }
                    }
                    Button("Remove exercise", systemImage: "minus.circle", role: .destructive) {
                        draft.items.removeAll { $0.id == item.id }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Options for \(item.exercise.name)")
            }
        }
    }

    private func targetField(_ title: String, _ value: Binding<Int?>) -> some View {
        LabeledContent(title) {
            TextField("Optional", text: Binding(get: { value.wrappedValue.map(String.init) ?? "" }, set: {
                if $0.isEmpty { value.wrappedValue = nil }
                else if let number = Int32($0), number > 0 { value.wrappedValue = Int(number) }
            }))
            .accessibilityLabel(title)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
        }
    }
}
