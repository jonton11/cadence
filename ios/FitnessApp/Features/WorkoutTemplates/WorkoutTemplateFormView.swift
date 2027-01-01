import SwiftUI

struct WorkoutTemplateFormView: View {
    let template: WorkoutTemplate?
    @ObservedObject var viewModel: WorkoutTemplatesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var form: WorkoutTemplateFormState
    @State private var isSaving = false

    @State private var creatingExercise = false
    @State private var choosingAnother = false
    @State private var exerciseSearch = ""
    @State private var saveFailed = false

    init(template: WorkoutTemplate?, viewModel: WorkoutTemplatesViewModel) {
        self.template = template
        self.viewModel = viewModel
        _form = State(initialValue: WorkoutTemplateFormState(template: template))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Lower body", text: $form.name)
                        .accessibilityLabel("Workout name")
                } header: {
                    Text("Workout name")
                } footer: {
                    if template == nil {
                        Text("Save this plan once, then start it whenever you train.")
                    }
                }

                ForEach($form.slots, id: \.localID) { $slot in
                    exerciseSection($slot)
                }

                exerciseSelection

                Section {
                    DisclosureGroup("Notes and focus tags") {
                        TextField("Notes", text: $form.notes, axis: .vertical)
                            .lineLimit(1...6)
                        TextField("Focus tags, separated by commas", text: $form.focusTags)
                            .textInputAutocapitalization(.words)
                    }
                }
                if let message = form.validationMessage, !form.slots.isEmpty {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(FitnessPalette.danger)
                        .listRowBackground(Color.clear)
                }
            }
            .disabled(isSaving)
            .navigationTitle(template == nil ? "New workout" : "Edit workout")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving" : "Save") {
                        isSaving = true
                        Task {
                            if await viewModel.save(form: form, template: template) {
                                dismiss()
                            } else {
                                saveFailed = true
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || form.validationMessage != nil)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .alert("Couldn’t save workout", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your exercises and try again. Your edits are still here.")
            }
            .task { _ = await viewModel.refreshExercises() }
            .sheet(isPresented: $creatingExercise) {
                ExerciseFormView(exercise: nil) { draft in
                    do {
                        let exercise = try await viewModel.createExercise(draft)
                        select(exercise)
                        return true
                    } catch {
                        return false
                    }
                }
            }
        }
    }

    private func select(_ exercise: Exercise) {
        form.addExercise(exercise)
        choosingAnother = false
        exerciseSearch = ""
    }

    @ViewBuilder
    private var exerciseSelection: some View {
        if form.slots.isEmpty || choosingAnother || viewModel.exercises.isEmpty {
            if !viewModel.exercises.isEmpty {
                ExerciseSelectionSection(exercises: viewModel.exercises, canCancel: !form.slots.isEmpty,
                                         choosingAnother: $choosingAnother, exerciseSearch: $exerciseSearch, select: select)
            }
            Button("Create exercise", systemImage: "plus.circle") { creatingExercise = true }
        } else {
            Button("Select another exercise", systemImage: "list.bullet") { choosingAnother = true }
        }
    }

    private func exerciseSection(_ binding: Binding<WorkoutTemplateSlotFormState>) -> some View {
        let slot = binding.wrappedValue
        let saved = template?.slots.first { $0.id == slot.id }
        let exercise = viewModel.exercises.first { $0.id == slot.defaultExerciseID }
        let name = exercise?.name ?? saved?.defaultExercise.name ?? slot.label
        let reps = Set(slot.sets.map(\.repRange))
        let summary = reps.count == 1 ? "\(slot.setCount) × \(reps.first ?? "") reps" : "\(slot.setCount) · Mixed reps"

        return Section {
            NavigationLink {
                WorkoutSetEditor(slot: binding)
            } label: {
                LabeledContent("Sets", value: summary)
            }
            if let index = slot.defaultIndex, slot.sets.contains(where: { $0.loadStrategy.usesWorkingLoad }) {
                decimalRow("Starting weight", value: binding.options[index].startingLoadValue)
            }
            HStack {
                Text("Rest (seconds)")
                Spacer()
                numberField("Rest seconds", value: binding.restSeconds)
            }
            NavigationLink {
                WorkoutAlternativesEditor(slot: binding, saved: saved, exercises: viewModel.exercises)
            } label: {
                LabeledContent("Alternatives", value: "\(max(0, slot.options.count - 1))")
            }
            DisclosureGroup("More options") {
                Picker("Exercise", selection: binding.defaultExerciseID) {
                    if exercise == nil, let saved {
                        Text("\(saved.defaultExercise.name) · Unavailable").tag(Optional(saved.defaultExerciseID))
                    }
                    ForEach(viewModel.exercises) { exercise in
                        Text(exercise.name).tag(Optional(exercise.id))
                    }
                }
                TextField("Exercise label", text: binding.label)
                    .accessibilityLabel("Exercise label")
                if let index = slot.defaultIndex {
                    decimalRow("Next weight", value: binding.options[index].nextLoadValue)
                    decimalRow("Weight increase", value: binding.options[index].progressionIncrement)
                }
            }
        } header: {
            HStack {
                Text(name)
                Spacer()
                Menu {
                    if let i = form.slots.firstIndex(where: { $0.localID == slot.localID }) {
                        if i > 0 {
                            Button("Move up", systemImage: "arrow.up") { form.slots.swapAt(i, i - 1) }
                        }
                        if i + 1 < form.slots.count {
                            Button("Move down", systemImage: "arrow.down") { form.slots.swapAt(i, i + 1) }
                        }
                    }
                    Button("Remove exercise", systemImage: "minus.circle", role: .destructive) {
                        form.slots.removeAll { $0.localID == slot.localID }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Options for \(name)")
            }
        } footer: {
            if let exercise, exercise.loadType.hasLoad, slot.sets.contains(where: { $0.loadStrategy.usesWorkingLoad }) {
                Text("Tracking in \(exercise.loadType.label.lowercased()). You can enter the weight while training.")
            }
        }
    }
}

private extension LoadStrategy {
    var usesWorkingLoad: Bool { self == .workingLoad || self == .percentageOfWorkingLoad }
}

struct WorkoutSetEditor: View {
    @Binding var slot: WorkoutTemplateSlotFormState

    var body: some View {
        Form {
            Stepper("Sets  \(slot.setCount)", value: $slot.setCount, in: 1...slot.setLimit)
            ForEach($slot.sets) { $set in
                Section {
                    Picker("Set type", selection: $set.setType) {
                        ForEach(SetType.allCases) { type in Text(type.label).tag(type) }
                    }
                    HStack {
                        Text("Reps")
                        Spacer()
                        numberField("Minimum reps", value: $set.repMin)
                        Text("to").foregroundStyle(.secondary)
                        numberField("Maximum reps", value: $set.repMax)
                    }
                    Picker("Weight", selection: $set.loadStrategy) {
                        ForEach(LoadStrategy.allCases) { strategy in
                            Text(strategy == .explicit ? "Fixed weight" : strategy.label).tag(strategy)
                        }
                    }
                    if set.loadStrategy == .explicit || set.loadStrategy == .percentageOfWorkingLoad {
                        decimalRow(set.loadStrategy == .explicit ? "Weight per set" : "Percentage", value: $set.loadValue,
                                   placeholder: "Required")
                    }
                } header: {
                    if let i = slot.sets.firstIndex(where: { $0.id == set.id }) {
                        HStack {
                            Text("Set \(i + 1)")
                            Spacer()
                            if slot.setCount > 1 {
                                Menu {
                                    Button("Remove set", systemImage: "minus.circle", role: .destructive) {
                                        slot.removeSet(set.id)
                                    }
                                } label: {
                                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Options for set \(i + 1)")
                            }
                        }
                    }
                } footer: {
                    if let message = set.validationMessage { Text(message).foregroundStyle(FitnessPalette.danger) }
                }
            }
        }
        .navigationTitle("Sets")
        .navigationBarTitleDisplayMode(.inline)
        .fitnessChrome()
    }
}

struct WorkoutAlternativesEditor: View {
    @Binding var slot: WorkoutTemplateSlotFormState
    let saved: WorkoutTemplateSlot?
    let exercises: [Exercise]
    @State private var choosing = false
    @State private var search = ""

    private var available: [Exercise] {
        exercises.filter { row in !slot.options.contains { $0.id == row.id } && row.archivedAt == nil }
    }

    private func name(_ id: UUID) -> String {
        if let row = exercises.first(where: { $0.id == id }) { return row.name }
        let prior = saved?.exerciseOptions.first { $0.exerciseID == id }
        return (prior?.exercise.name ?? slot.label) + " · Unavailable"
    }

    var body: some View {
        Form {
            if let id = slot.defaultExerciseID {
                Section("Default exercise") { Text(name(id)) }
            }
            if slot.options.count > 1 {
                Section("Saved alternatives") {
                    ForEach($slot.options) { $option in
                        if option.id != slot.defaultExerciseID {
                            DisclosureGroup(name(option.id)) {
                                decimalRow("Starting weight", value: $option.startingLoadValue)
                                decimalRow("Next weight", value: $option.nextLoadValue)
                                decimalRow("Weight increase", value: $option.progressionIncrement)
                                if !option.valid { Text("Use positive numbers or zero.").foregroundStyle(FitnessPalette.danger) }
                                if exercises.contains(where: { $0.id == option.id }) {
                                    Button("Make default") { slot.defaultExerciseID = option.id }
                                        .buttonStyle(.borderless)
                                }
                                Button("Remove alternative", role: .destructive) { slot.removeOption(option.id) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            if available.isEmpty {
                Text("No other exercises available.").foregroundStyle(.secondary)
            } else if choosing {
                ExerciseSelectionSection(exercises: available, canCancel: true, choosingAnother: $choosing,
                                         exerciseSearch: $search) { exercise in
                    slot.addOption(exercise.id)
                    search = ""
                    choosing = false
                }
            } else {
                Button("Add alternative", systemImage: "plus.circle") { choosing = true }
            }
        }
        .navigationTitle("Alternatives")
        .navigationBarTitleDisplayMode(.inline)
        .fitnessChrome()
    }
}

private func numberField(_ title: String, value: Binding<String>) -> some View {
    TextField(title, text: value)
        .accessibilityLabel(title)
        .keyboardType(.numberPad)
        .multilineTextAlignment(.center)
        .frame(width: 64)
        .textFieldStyle(.roundedBorder)
}

private func decimalRow(_ title: String, value: Binding<String>, placeholder: String = "Optional") -> some View {
    HStack {
        Text(title)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        Spacer()
        TextField(placeholder, text: value)
            .accessibilityLabel(title)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
    }
}

struct ExerciseSelectionSection: View {
    let exercises: [Exercise]
    let canCancel: Bool
    @Binding var choosingAnother: Bool
    @Binding var exerciseSearch: String
    let select: (Exercise) -> Void

    var body: some View {
        let showLoadTypes = exercises.showsLoadTypes
        let matches = exercises.filter {
            exerciseSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(exerciseSearch)
        }
        return Section {
            if exercises.count > 5 {
                TextField("Search exercises", text: $exerciseSearch)
                    .autocorrectionDisabled()
            }
            if matches.isEmpty {
                Text("No matching exercises").foregroundStyle(FitnessPalette.muted)
            }
            ForEach(matches) { exercise in
                Button {
                    select(exercise)
                } label: {
                    HStack {
                        ExerciseRowLabel(exercise: exercise, showLoadTypes: showLoadTypes)
                        Spacer()
                        Image(systemName: "plus.circle")
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Select \(exercise.name)")
            }
        } header: {
            HStack {
                Text("Select an exercise")
                Spacer()
                if canCancel {
                    Button("Cancel") {
                        choosingAnother = false
                        exerciseSearch = ""
                    }
                }
            }
        }
    }
}
