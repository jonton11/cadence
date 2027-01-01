import Foundation

// Use the same identifiers in the plan, session snapshot and upload, even if
// the workout is finished before the plan reaches the Mac.
struct PlanChange: Codable, Equatable {
    struct Version: Codable, Equatable {
        let id: UUID
        var lock_version: Int
    }

    struct Edit: Codable, Equatable {
        let client_id: UUID
        var base_slots: [Version]
        var workout_template: WorkoutTemplatePayload

        init(plan: WorkoutTemplate, original: WorkoutTemplate?) {
            client_id = plan.id
            base_slots = original?.slotVersions ?? []
            workout_template = WorkoutTemplateFormState(template: plan).payload(lockVersion: original?.lockVersion)
        }

        mutating func advance(after saved: WorkoutTemplate, includingSlots: Bool) {
            workout_template.lockVersion = saved.lockVersion
            guard includingSlots else { return }
            base_slots = saved.slotVersions
            for i in workout_template.slots.indices {
                let id = workout_template.slots[i].id
                workout_template.slots[i].lockVersion = saved.slots.first { $0.id == id }?.lockVersion
            }
        }

        func matches(_ remote: WorkoutTemplate) -> Bool {
            var normalized = self
            normalized.advance(after: remote, includingSlots: true)
            return remote.archivedAt == nil && normalized == Edit(plan: remote, original: remote)
        }
    }

    enum Action: Codable, Equatable {
        case save(Edit)
        case order([Version])
        case archive(Version, String?)
    }
    var id = UUID()
    var action: Action
    // Local queue metadata only. Rails still receives the existing Edit payload.
    var removedOptionIDs: Set<UUID>?

    static func saving(_ plan: WorkoutTemplate, original: WorkoutTemplate?) -> PlanChange {
        var change = PlanChange(action: .save(.init(plan: plan, original: original)))
        if let original {
            let removed = original.optionIDs.subtracting(plan.optionIDs)
            if !removed.isEmpty { change.removedOptionIDs = removed }
        }
        return change
    }

    func waitsForSwaps(in state: ActiveWorkoutState) -> Bool {
        guard let removedOptionIDs, edits(state.session.workoutTemplateID) else { return false }
        // An active workout can still select any of its original alternatives.
        if state.session.status == .active, let snapshot = state.workoutTemplate,
           !snapshot.optionIDs.isDisjoint(with: removedOptionIDs) { return true }
        return state.session.exercises.contains { row in
            guard state.pendingSwapIDs.contains(row.id) else { return false }
            if let option = row.workoutTemplateExerciseOptionID { return removedOptionIDs.contains(option) }
            guard case .save(let edit) = action else { return false }
            return !edit.workout_template.slots.contains { $0.id == row.workoutTemplateSlotID }
        }
    }

    func edits(_ id: UUID) -> Bool {
        if case .save(let edit) = action { return edit.client_id == id }
        return false
    }

    func changesArchive(_ id: UUID) -> Bool {
        if case .archive(let row, _) = action { return row.id == id }
        return false
    }

    mutating func advance(after saved: WorkoutTemplate, includingSlots: Bool) {
        switch action {
        case .archive(var row, let date) where row.id == saved.id:
            row.lock_version = saved.lockVersion
            action = .archive(row, date)
        case .save(var edit) where edit.client_id == saved.id:
            edit.advance(after: saved, includingSlots: includingSlots)
            action = .save(edit)
        case .order(var rows):
            if let index = rows.firstIndex(where: { $0.id == saved.id }) {
                rows[index].lock_version = saved.lockVersion
                action = .order(rows)
            }
        default: break
        }
    }
}

extension WorkoutTemplate {
    fileprivate var optionIDs: Set<UUID> { Set(slots.flatMap { $0.exerciseOptions.map(\.id) }) }

    var slotVersions: [PlanChange.Version] { slots.map { .init(id: $0.id, lock_version: $0.lockVersion) } }

    static func local(_ form: WorkoutTemplateFormState, original: WorkoutTemplate?,
                      exercises: [Exercise]) throws -> WorkoutTemplate {
        let now = Date.now.apiTimestamp
        let input = form.payload(lockVersion: original?.lockVersion)
        guard form.validationMessage == nil, input.slots.count == form.slots.count else {
            throw WorkoutTemplateAPIError.requestFailed
        }
        var plan = original ?? WorkoutTemplate(id: UUID(), name: "", createdAt: now, updatedAt: now,
                                               lockVersion: 0, slots: [])
        plan.name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        plan.notes = input.notes
        plan.focusTags = input.focusTags
        plan.updatedAt = now
        plan.slots = try input.slots.map { slot in
            let old = original?.slots.first { $0.id == slot.id }
            let sets = slot.setPrescriptions.map { set in
                WorkoutTemplateSetPrescription(id: set.id ?? UUID(), position: set.position, setType: set.setType,
                    repMin: set.repMin, repMax: set.repMax, loadStrategy: set.loadStrategy,
                    loadValue: set.loadValue, createdAt: now, updatedAt: now)
            }
            let options = try slot.exerciseOptions.map { row in
                let prior = old?.exerciseOptions.first { $0.id == row.id }
                guard let summary = exercises.first(where: { $0.id == row.exerciseID })?.summary ?? prior?.exercise else {
                    throw WorkoutTemplateAPIError.requestFailed
                }
                var option = WorkoutTemplateExerciseOption(id: row.id ?? UUID(), position: row.position,
                    exerciseID: row.exerciseID, exercise: summary, isDefault: row.exerciseID == slot.defaultExerciseID,
                    startingLoadValue: row.startingLoadValue, nextLoadValue: row.nextLoadValue,
                    calculatedNextLoadValue: prior?.calculatedNextLoadValue, progressionIncrement: row.progressionIncrement,
                    createdAt: prior?.createdAt ?? now, updatedAt: now)
                let working: Double?
                if let prior, prior.plannedSessionSets?.isEmpty == true {
                    // A unit change invalidated the old targets. A rename or a
                    // schedule edit must not bring the previous weights back.
                    let start = row.startingLoadValue != prior.startingLoadValue ? row.startingLoadValue : nil
                    let next = row.nextLoadValue != prior.nextLoadValue ? row.nextLoadValue : nil
                    guard let replacement = next ?? start else {
                        option.plannedSessionSets = []
                        return option
                    }
                    option.startingLoadValue = start
                    option.nextLoadValue = next
                    option.calculatedNextLoadValue = nil
                    if row.progressionIncrement == prior.progressionIncrement { option.progressionIncrement = nil }
                    working = replacement
                } else if let prior, row.startingLoadValue == prior.startingLoadValue && row.nextLoadValue == prior.nextLoadValue {
                    working = prior.plannedWorkingLoadValue
                } else if let prior, prior.calculatedNextLoadValue != nil || prior.plannedWorkingLoadValue != prior.startingLoadValue {
                    working = row.nextLoadValue ?? prior.calculatedNextLoadValue ?? row.startingLoadValue
                } else {
                    working = row.startingLoadValue
                }
                option.plannedWorkingLoadValue = working
                option.plannedSessionSets = sets.map { set in
                    let load: Double?
                    switch set.loadStrategy {
                    case .workingLoad: load = working
                    case .explicit: load = set.loadValue
                    case .percentageOfWorkingLoad: load = working.flatMap { value in set.loadValue.map { value * $0 / 100 } }
                    case .none, .bodyweight: load = nil
                    }
                    return WorkoutTemplateSessionSetPlan(workoutTemplateSetPrescriptionID: set.id, plannedLoadValue: load)
                }
                return option
            }
            guard let selected = options.first(where: \.isDefault) else { throw WorkoutTemplateAPIError.requestFailed }
            return WorkoutTemplateSlot(id: slot.id ?? UUID(), position: slot.position, label: slot.label,
                defaultExerciseID: slot.defaultExerciseID, defaultExercise: selected.exercise, restSeconds: slot.restSeconds,
                createdAt: old?.createdAt ?? now, updatedAt: now, lockVersion: old?.lockVersion ?? 0,
                exerciseOptions: options, setPrescriptions: sets)
        }
        return plan
    }
}

extension WorkoutConfigurationSnapshot {
    mutating func setArchived(_ archived: Bool, templateID: UUID, now: Date) -> Bool {
        guard let index = templates.firstIndex(where: { $0.id == templateID }),
              (templates[index].archivedAt != nil) != archived else { return false }
        var row = templates.remove(at: index)
        row.archivedAt = archived ? now.apiTimestamp : nil
        templates.append(row)
        queue(.init(action: .archive(.init(id: row.id, lock_version: row.lockVersion), row.archivedAt)))
        return true
    }

    func hasPlanEdit(_ id: UUID) -> Bool {
        planChanges?.contains { $0.edits(id) } == true
    }

    mutating func queue(_ change: PlanChange) {
        planChanges = (planChanges ?? []) + [change]
    }

    mutating func acknowledge(_ change: PlanChange, saved: [WorkoutTemplate]) {
        guard var pending = planChanges, pending.first?.id == change.id else { return }
        pending.removeFirst()
        let edit: Bool
        if case .save = change.action { edit = true } else { edit = false }
        for plan in saved {
            for i in pending.indices { pending[i].advance(after: plan, includingSlots: edit) }
            guard let index = templates.firstIndex(where: { $0.id == plan.id }) else { continue }
            let newerEdit = pending.contains { $0.edits(plan.id) || $0.changesArchive(plan.id) }
            if newerEdit {
                templates[index].lockVersion = plan.lockVersion
                if edit {
                    for i in templates[index].slots.indices {
                        let id = templates[index].slots[i].id
                        if let slot = plan.slots.first(where: { $0.id == id }) {
                            templates[index].slots[i].lockVersion = slot.lockVersion
                        }
                    }
                }
            } else { templates[index] = plan }
        }
        planChanges = pending
        reapplyExercises()
    }
}
