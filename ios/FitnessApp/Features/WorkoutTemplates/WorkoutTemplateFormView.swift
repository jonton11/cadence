import SwiftUI

struct WorkoutTemplateFormView: View {
    let template: WorkoutTemplate?
    @ObservedObject var viewModel: WorkoutTemplatesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var form: WorkoutTemplateFormState
    @State private var isSaving = false

    private enum ExerciseSheet: Identifiable {
        case choose, create
        var id: Self { self }
    }

    @State private var exerciseSheet: ExerciseSheet?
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

                Section {
                    addExerciseButton
                } footer: {
                    if form.slots.isEmpty {
                        Text("Add an exercise to choose your sets and reps.")
                    }
                }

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
                Text("Check your connection and try again. Your edits are still here.")
            }
            .sheet(item: $exerciseSheet) { sheet in
                switch sheet {
                case .create:
                    ExerciseFormView(exercise: nil) { draft in
                        do {
                            let exercise = try await viewModel.createExercise(draft)
                            form.addExercise(exercise)
                            return true
                        } catch {
                            return false
                        }
                    }
                case .choose:
                    exercisePicker
                }
            }
        }
    }

    private var addExerciseButton: some View {
        Button("Add exercise", systemImage: "plus.circle.fill") {
            exerciseSearch = ""
            exerciseSheet = viewModel.exercises.isEmpty ? .create : .choose
        }
    }

    private var exercisePicker: some View {
        let matches = viewModel.exercises.filter {
            exerciseSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(exerciseSearch)
        }
        return NavigationStack {
            List {
                Button("Create new exercise", systemImage: "plus.circle.fill") {
                    exerciseSheet = .create
                }
                Section("Your exercises") {
                    if matches.isEmpty {
                        Text("No matching exercises").foregroundStyle(FitnessPalette.muted)
                    }
                    ForEach(matches) { exercise in
                        Button {
                            form.addExercise(exercise)
                            exerciseSheet = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(exercise.name).font(.headline).foregroundStyle(FitnessPalette.ink)
                                Text("\(exercise.primaryMuscleGroup) · \(exercise.loadType.label)")
                                    .font(.subheadline)
                                    .foregroundStyle(FitnessPalette.muted)
                            }
                        }
                        .accessibilityLabel(exercise.name)
                    }
                }
            }
            .searchable(text: $exerciseSearch, prompt: "Search exercises")
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { exerciseSheet = nil }
                }
            }
        }
    }

    private func exerciseSection(_ binding: Binding<WorkoutTemplateSlotFormState>) -> some View {
        let slot = binding.wrappedValue
        let id = slot.localID
        let exercise = viewModel.exercises.first { $0.id == slot.defaultExerciseID }

        return Section {
            if slot.id == nil {
                Stepper("Sets  \(slot.setCount)", value: binding.setCount, in: 1...12)
            } else if slot.setCount > 1 {
                Text("Editing the first of \(slot.setCount) sets. The remaining sets stay as saved.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Reps")
                Spacer()
                numberField("Minimum reps", value: binding.repMin)
                Text("to").foregroundStyle(.secondary)
                numberField("Maximum reps", value: binding.repMax)
            }
            if slot.loadStrategy == .workingLoad || slot.loadStrategy == .percentageOfWorkingLoad {
                decimalRow("Starting weight", value: binding.startingLoadValue)
            }
            HStack {
                Text("Rest (seconds)")
                Spacer()
                numberField("Rest seconds", value: binding.restSeconds)
            }
            DisclosureGroup("More options") {
                if slot.id != nil {
                    Picker("Exercise", selection: binding.defaultExerciseID) {
                        ForEach(viewModel.exercises) { exercise in
                            Text(exercise.name).tag(Optional(exercise.id))
                        }
                    }
                }
                TextField("Exercise label", text: binding.label)
                    .accessibilityLabel("Exercise label")
                Picker("Set type", selection: binding.setType) {
                    ForEach(SetType.allCases) { type in Text(type.label).tag(type) }
                }
                Picker("Weight per set", selection: binding.loadStrategy) {
                    ForEach(LoadStrategy.allCases) { strategy in Text(strategy.label).tag(strategy) }
                }
                if slot.loadStrategy == .explicit || slot.loadStrategy == .percentageOfWorkingLoad {
                    decimalRow(slot.loadStrategy == .explicit ? "Weight" : "Percentage", value: binding.loadValue)
                }
                decimalRow("Next weight", value: binding.nextLoadValue)
                decimalRow("Weight increase", value: binding.progressionIncrement)
                Button("Remove exercise", role: .destructive) {
                    form.slots.removeAll { $0.localID == id }
                }
            }
        } header: {
            Text(exercise?.name ?? slot.label)
        } footer: {
            if let exercise, slot.loadStrategy == .workingLoad {
                Text("Tracking in \(exercise.loadType.label.lowercased()). You can enter the weight while training.")
            }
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

    private func decimalRow(_ title: String, value: Binding<String>) -> some View {
        HStack {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer()
            TextField("Optional", text: value)
                .accessibilityLabel(title)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
        }
    }
}
