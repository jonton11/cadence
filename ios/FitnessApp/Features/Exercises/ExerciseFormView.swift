import SwiftUI

struct ExerciseFormView: View {
    let exercise: Exercise?
    let onSave: (ExerciseFormState) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var form: ExerciseFormState
    @State private var isSaving = false
    @State private var saveFailed = false

    let conflict: Exercise?
    let canChangeWorkoutUnit: Bool?

    init(
        exercise: Exercise?,
        conflict: Exercise? = nil,
        canChangeWorkoutUnit: Bool? = nil,
        onSave: @escaping (ExerciseFormState) async -> Bool
    ) {
        self.conflict = conflict
        self.canChangeWorkoutUnit = canChangeWorkoutUnit
        self.exercise = exercise
        self.onSave = onSave
        _form = State(initialValue: ExerciseFormState(exercise: exercise))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let conflict {
                    Section("Changed on Mac") {
                        Text(conflict.name)
                        if conflict.archivedAt != nil {
                            Text("Restore this exercise on the Mac before syncing.")
                        } else {
                            Text("Saving replaces the Mac version with the details below.")
                            Button("Use Mac details") { form = ExerciseFormState(exercise: conflict) }
                        }
                    }
                }
                ExerciseFormFields(form: $form, originalUnit: exercise?.loadType, canChangeWorkoutUnit: canChangeWorkoutUnit)
            }
            .fitnessChrome()
            .navigationTitle(exercise == nil ? "New exercise" : "Edit exercise")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .alert("Couldn’t save exercise", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check any link you entered or reopen the exercise to review changes. Your entries are still here.")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving" : "Save") {
                        Task {
                            isSaving = true
                            if await onSave(form) {
                                dismiss()
                            } else {
                                saveFailed = true
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || !form.canSave || conflict?.archivedAt != nil)
                }
            }
        }
    }
}

struct ExerciseFormFields: View {
    @Binding var form: ExerciseFormState
    var originalUnit: LoadType?
    var canChangeWorkoutUnit: Bool?
    @State private var showDetails: Bool

    init(form: Binding<ExerciseFormState>, originalUnit: LoadType? = nil, canChangeWorkoutUnit: Bool? = nil) {
        _form = form
        self.originalUnit = originalUnit
        self.canChangeWorkoutUnit = canChangeWorkoutUnit
        _showDetails = State(initialValue: canChangeWorkoutUnit != nil)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Exercise name").font(.subheadline.weight(.medium))
                TextField("e.g. Goblet squat", text: $form.name)
                    .accessibilityLabel("Exercise name")
            }
            Picker("Track by", selection: $form.loadType) {
                ForEach(LoadType.allCases) { loadType in
                    Text(loadType.label).tag(loadType)
                }
            }
        } footer: {
            if let originalUnit, originalUnit != form.loadType {
                if canChangeWorkoutUnit == true {
                    Text("This exercise and future workouts will use the new unit. Previous weights won’t carry over.")
                } else {
                    Text("The new unit applies to future workouts. Recorded sets keep their original unit.")
                }
            } else if canChangeWorkoutUnit != nil {
                Text("Changes save to your exercise library on this iPhone.")
            } else {
                Text("Choose Bodyweight for exercises like push-ups.")
            }
        }

        Section {
            DisclosureGroup("Optional details", isExpanded: $showDetails) {
                TextField("Main muscle group", text: $form.primaryMuscleGroup)
                TextField("Other muscle groups", text: $form.secondaryMuscleGroups)
                TextField("Video or reference link", text: $form.externalURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                VStack(alignment: .leading, spacing: 6) {
                    if canChangeWorkoutUnit != nil {
                        Text("Notes").font(.subheadline.weight(.medium))
                    }
                    TextField(canChangeWorkoutUnit == nil ? "Notes" : "Seat or cable setting", text: $form.notes, axis: .vertical)
                        .lineLimit(1...6)
                        .accessibilityLabel("Notes")
                }
            }
        }
    }
}
