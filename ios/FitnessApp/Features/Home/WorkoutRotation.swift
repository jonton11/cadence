import SwiftUI

struct WorkoutRotation: Codable, Equatable {
    struct Step: Codable, Equatable, Identifiable {
        var id = UUID()
        let templateID: UUID
    }

    static let key = "workout_rotation"
    var steps: [Step]
    var nextID: UUID?
    private var lastAdvancedSessionID: UUID?

    init(templateIDs: [UUID], after previous: UUID? = nil) {
        steps = templateIDs.map { Step(templateID: $0) }
        if let previous, let index = templateIDs.firstIndex(of: previous),
           templateIDs.lastIndex(of: previous) == index {
            nextID = steps[(index + 1) % steps.count].id
        } else {
            nextID = steps.first?.id
        }
    }

    var next: Step? { steps.first { $0.id == nextID } }

    mutating func advance(after session: WorkoutSession) -> Bool {
        guard session.status == .completed, session.id != lastAdvancedSessionID,
              let index = steps.firstIndex(where: { $0.id == nextID }),
              steps[index].templateID == session.workoutTemplateID else { return false }
        nextID = steps[(index + 1) % steps.count].id
        lastAdvancedSessionID = session.id
        return true
    }

    static func load(from database: FitnessLocalDatabase = .shared) throws -> Self? {
        guard let data = try database.data(forKey: key) else { return nil }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

struct RotationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorkoutRotation
    @State private var failed = false
    private let templates: [WorkoutTemplate]
    private let enabled: Bool

    init(rotation: WorkoutRotation?, templates: [WorkoutTemplate], previous: UUID?) {
        self.templates = templates
        enabled = rotation != nil
        _draft = State(initialValue: rotation ?? WorkoutRotation(templateIDs: templates.map(\.id), after: previous))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draft.steps) { step in
                        let name = templates.first { $0.id == step.templateID }?.name
                        let selected = draft.nextID == step.id
                        Button {
                            draft.nextID = step.id
                        } label: {
                            HStack {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? FitnessPalette.accent : FitnessPalette.muted)
                                Text(name ?? "Unavailable workout")
                                    .foregroundStyle(name == nil ? FitnessPalette.danger : FitnessPalette.ink)
                                Spacer()
                                if selected { Text("Next").font(.subheadline.bold()) }
                            }
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityHint("Set as the next workout")
                    }
                    .onMove { draft.steps.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete {
                        draft.steps.remove(atOffsets: $0)
                        if draft.next == nil { draft.nextID = draft.steps.first?.id }
                    }
                    Menu {
                        ForEach(templates) { template in
                            Button(template.name) {
                                let step = WorkoutRotation.Step(templateID: template.id)
                                draft.steps.append(step)
                                if draft.next == nil { draft.nextID = step.id }
                            }
                        }
                    } label: {
                        Label("Add workout", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(templates.isEmpty)
                } header: {
                    Text("Tap the workout to do next")
                } footer: {
                    Text("Drag to reorder or add the same workout twice. Finishing the next workout advances the rotation on this iPhone, even offline.")
                }
                if hasUnavailable {
                    Text("Remove unavailable workouts before saving. Your saved workouts stay in the library.")
                        .foregroundStyle(FitnessPalette.danger)
                }
                if enabled {
                    Button("Turn off rotation", role: .destructive) { save(nil) }
                }
                if failed { Text("Couldn’t save rotation. Try again.").foregroundStyle(FitnessPalette.danger) }
            }
            .environment(\.editMode, .constant(.active))
            .fitnessChrome()
            .navigationTitle("Workout rotation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft) }
                        .disabled(draft.next == nil || hasUnavailable)
                }
            }
        }
    }

    private var hasUnavailable: Bool {
        draft.steps.contains { step in !templates.contains { $0.id == step.templateID } }
    }

    private func save(_ rotation: WorkoutRotation?) {
        do {
            if let rotation {
                try FitnessLocalDatabase.shared.save(JSONEncoder().encode(rotation), forKey: WorkoutRotation.key)
            } else {
                try FitnessLocalDatabase.shared.deleteValue(forKey: WorkoutRotation.key)
            }
            dismiss()
        } catch {
            failed = true
        }
    }
}
