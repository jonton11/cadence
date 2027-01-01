import Foundation

struct WorkoutTemplateFormState: Equatable {
    var name: String
    var notes: String
    var focusTags: String
    var slots: [WorkoutTemplateSlotFormState]

    init(template: WorkoutTemplate? = nil) {
        name = template?.name ?? ""
        notes = template?.notes ?? ""
        focusTags = template?.focusTags.joined(separator: ", ") ?? ""
        slots = template?.slots.sorted { $0.position < $1.position }.map(WorkoutTemplateSlotFormState.init(slot:)) ?? []
    }

    mutating func addExercise(_ exercise: Exercise) {
        var slot = WorkoutTemplateSlotFormState(defaultExerciseID: exercise.id)
        slot.label = exercise.name
        if exercise.loadType == .bodyweight { slot.sets[0].loadStrategy = .bodyweight }
        if exercise.loadType == .none { slot.sets[0].loadStrategy = .none }
        slots.append(slot)
    }

    var validationMessage: String? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Give your workout a name."
        }
        guard !slots.isEmpty else { return "Add at least one exercise." }
        for (index, slot) in slots.enumerated() {
            if let message = slot.validationMessage {
                return "Exercise \(index + 1) — \(message)"
            }
        }
        return nil
    }

    func payload(lockVersion: Int?) -> WorkoutTemplatePayload {
        WorkoutTemplatePayload(
            name: name,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            focusTags: focusTags.uniqueCommaSeparatedValues,
            archivedAt: nil,
            lockVersion: lockVersion,
            slots: slots.enumerated().compactMap { index, slot in
                slot.payload(position: index + 1)
            }
        )
    }
}

struct WorkoutSetDraft: Equatable, Identifiable {
    var id = UUID()
    var prescriptionID: UUID?
    var setType: SetType = .working
    var repMin = "5"
    var repMax = "8"
    var loadStrategy: LoadStrategy = .workingLoad
    var loadValue = ""

    init(_ saved: WorkoutTemplateSetPrescription? = nil) {
        guard let saved else { return }
        prescriptionID = saved.id
        setType = saved.setType
        repMin = String(saved.repMin)
        repMax = String(saved.repMax)
        loadStrategy = saved.loadStrategy
        loadValue = saved.loadValue.draftString
    }

    var repRange: String { repMin == repMax ? repMin : "\(repMin)–\(repMax)" }

    var validationMessage: String? {
        guard let min = Int32(repMin), let max = Int32(repMax), min > 0, max >= min else {
            return "Enter a valid rep range, starting at 1 or higher."
        }
        if loadStrategy.requiresValue {
            guard let value = loadValue.optionalDouble, value.isFinite, value >= 0 else {
                return "Enter the weight or percentage for this set."
            }
        }
        return nil
    }

    func payload(position: Int) -> WorkoutTemplateSetPrescriptionPayload {
        .init(id: prescriptionID, position: position, setType: setType,
              repMin: Int(repMin) ?? 0, repMax: Int(repMax) ?? 0,
              loadStrategy: loadStrategy, loadValue: loadStrategy.requiresValue ? loadValue.optionalDouble : nil)
    }
}

struct WorkoutOptionDraft: Identifiable, Equatable {
    let id: UUID // Exercise ID, unique within this slot.
    var optionID: UUID?
    var startingLoadValue = ""
    var nextLoadValue = ""
    var progressionIncrement = ""

    init(id: UUID) { self.id = id }

    init(_ saved: WorkoutTemplateExerciseOption) {
        id = saved.exerciseID
        optionID = saved.id
        startingLoadValue = saved.startingLoadValue.draftString
        nextLoadValue = saved.nextLoadValue.draftString
        progressionIncrement = saved.progressionIncrement.draftString
    }

    var valid: Bool {
        [startingLoadValue, nextLoadValue, progressionIncrement].allSatisfy { amount in
            if amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            guard let value = amount.optionalDouble else { return false }
            return value.isFinite && value >= 0
        }
    }

    func payload(position: Int) -> WorkoutTemplateExerciseOptionPayload {
        .init(id: optionID, position: position, exerciseID: id,
              startingLoadValue: startingLoadValue.optionalDouble, nextLoadValue: nextLoadValue.optionalDouble,
              progressionIncrement: progressionIncrement.optionalDouble)
    }
}

struct WorkoutTemplateSlotFormState: Equatable {
    let localID = UUID()
    var id: UUID?
    var lockVersion: Int?
    var label = ""
    var restSeconds = "180"
    var sets = [WorkoutSetDraft()]
    var options: [WorkoutOptionDraft] = []
    private var removedOptions: [UUID: WorkoutOptionDraft] = [:]
    private var trimmedSets: [WorkoutSetDraft] = []
    var defaultExerciseID: UUID? {
        didSet {
            if let defaultExerciseID { addOption(defaultExerciseID) }
        }
    }

    init(defaultExerciseID: UUID?) {
        self.defaultExerciseID = defaultExerciseID
        if let defaultExerciseID { addOption(defaultExerciseID) }
    }

    init(slot: WorkoutTemplateSlot) {
        id = slot.id
        lockVersion = slot.lockVersion
        label = slot.label
        defaultExerciseID = slot.defaultExerciseID
        restSeconds = String(slot.restSeconds)
        options = slot.exerciseOptions.sorted { $0.position < $1.position }.map(WorkoutOptionDraft.init)
        addOption(slot.defaultExerciseID)
        if !slot.setPrescriptions.isEmpty {
            sets = slot.setPrescriptions.sorted { $0.position < $1.position }.map { WorkoutSetDraft($0) }
        }
    }

    var defaultIndex: Int? { options.firstIndex { $0.id == defaultExerciseID } }

    mutating func addOption(_ id: UUID) {
        guard !options.contains(where: { $0.id == id }) else { return }
        options.append(removedOptions.removeValue(forKey: id) ?? WorkoutOptionDraft(id: id))
    }

    mutating func removeOption(_ id: UUID) {
        guard id != defaultExerciseID, let i = options.firstIndex(where: { $0.id == id }) else { return }
        removedOptions[id] = options.remove(at: i)
    }

    var setLimit: Int { max(12, sets.count + trimmedSets.count) }

    mutating func removeSet(_ id: UUID) {
        guard sets.count > 1 else { return }
        sets.removeAll { $0.id == id }
        trimmedSets.removeAll()
    }

    var setCount: Int {
        get { sets.count }
        set {
            guard newValue > 0 else { return }
            while sets.count > newValue { trimmedSets.append(sets.removeLast()) }
            while sets.count < newValue {
                // Undoing a step down restores the original targets and saved ID.
                if let saved = trimmedSets.popLast() {
                    sets.append(saved)
                } else {
                    var row = sets.last ?? WorkoutSetDraft()
                    row.id = UUID()
                    row.prescriptionID = nil
                    sets.append(row)
                }
            }
        }
    }

    var validationMessage: String? {
        guard defaultIndex != nil, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Choose an exercise and give it a name."
        }
        guard let rest = Int32(restSeconds), rest >= 0 else { return "Enter a rest time in seconds." }
        guard !sets.isEmpty else { return "Add at least one set." }
        for (index, set) in sets.enumerated() {
            if let error = set.validationMessage { return "Set \(index + 1) — \(error)" }
        }
        if let option = options.first(where: { !$0.valid }) {
            return option.id == defaultExerciseID ? "Use positive numbers or zero for weights and increases." :
                "Check the weights and increases in Alternatives."
        }
        return nil
    }

    func payload(position: Int) -> WorkoutTemplateSlotPayload? {
        guard let defaultExerciseID else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return .init(id: id, position: position, label: trimmed, defaultExerciseID: defaultExerciseID,
                     restSeconds: Int(restSeconds) ?? 0, lockVersion: lockVersion,
                     exerciseOptions: options.enumerated().map { $1.payload(position: $0 + 1) },
                     setPrescriptions: sets.enumerated().map { $1.payload(position: $0 + 1) })
    }
}

private extension LoadStrategy {
    var requiresValue: Bool {
        self == .percentageOfWorkingLoad || self == .explicit
    }
}

private extension Optional where Wrapped == Double {
    var draftString: String {
        guard let self else {
            return ""
        }

        return String(self)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var optionalDouble: Double? {
        let trimmedValue = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedValue.isEmpty ? nil : Double(trimmedValue)
    }

    var uniqueCommaSeparatedValues: [String] {
        var seen = Set<String>()

        return split(separator: ",").compactMap { value in
            let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, seen.insert(tag).inserted else {
                return nil
            }

            return tag
        }
    }
}
