import SwiftUI

struct ExerciseFormView: View {
    let exercise: Exercise?
    let onSave: (ExerciseFormState) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var form: ExerciseFormState
    @State private var isSaving = false
    @State private var saveFailed = false

    init(
        exercise: Exercise?,
        onSave: @escaping (ExerciseFormState) async -> Bool
    ) {
        self.exercise = exercise
        self.onSave = onSave
        _form = State(initialValue: ExerciseFormState(exercise: exercise))
    }

    var body: some View {
        NavigationStack {
            Form {
                ExerciseFormFields(form: $form)
            }
            .fitnessChrome()
            .navigationTitle(exercise == nil ? "New exercise" : "Edit exercise")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .alert("Couldn’t save exercise", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your connection and any link you entered. Your entries are still here.")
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
                    .disabled(isSaving || !form.canSave)
                }
            }
        }
    }
}

struct ExerciseFormFields: View {
    @Binding var form: ExerciseFormState

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Exercise name").font(.subheadline.weight(.medium))
                TextField("e.g. Goblet squat", text: $form.name)
                    .accessibilityLabel("Exercise name")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Main muscle group").font(.subheadline.weight(.medium))
                TextField("e.g. Quads", text: $form.primaryMuscleGroup)
                    .accessibilityLabel("Main muscle group")
            }
            Picker("Track by", selection: $form.loadType) {
                ForEach(LoadType.allCases) { loadType in
                    Text(loadType.label).tag(loadType)
                }
            }
        } footer: {
            Text("Choose Bodyweight for exercises like push-ups.")
        }

        Section("Optional details") {
            TextField("Other muscle groups", text: $form.secondaryMuscleGroups)
            TextField("Video or reference link", text: $form.externalURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
            TextField("Notes", text: $form.notes, axis: .vertical)
                .lineLimit(1...6)
        }
    }
}
