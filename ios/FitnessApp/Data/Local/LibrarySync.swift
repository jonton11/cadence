import Foundation

struct ExerciseChange: Codable, Equatable {
    var id = UUID()
    var exercise: Exercise
    var isNew: Bool
    var conflict: Exercise?
    var invalid = false
    var archiveOnly: Bool?

    var payload: ExercisePayload {
        var value = ExerciseFormState(exercise: exercise).payload(lockVersion: isNew ? nil : exercise.lockVersion)
        value.secondaryMuscleGroups = exercise.secondaryMuscleGroups
        return value
    }
}

extension Exercise {
    var summary: TemplateExerciseSummary {
        .init(id: id, name: name, primaryMuscleGroup: primaryMuscleGroup, loadType: loadType, archivedAt: archivedAt)
    }
}

extension WorkoutConfigurationSnapshot {
    mutating func apply(_ exercise: Exercise) {
        exercises.removeAll { $0.id == exercise.id }
        exercises.append(exercise)
        exercises.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for i in templates.indices { templates[i].apply(exercise.summary) }
    }

    mutating func refreshExercises(_ remote: [Exercise]) {
        exercises = remote
        reapplyExercises()
    }

    mutating func reapplyExercises() {
        for change in exerciseChanges ?? [] {
            if change.archiveOnly == true, let index = exercises.firstIndex(where: { $0.id == change.exercise.id }) {
                exercises[index].archivedAt = change.exercise.archivedAt
            } else {
                apply(change.exercise)
            }
        }
        refreshArchiveFlags()
    }

    mutating func refreshArchiveFlags() {
        let byID = Dictionary(exercises.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for i in templates.indices {
            for j in templates[i].slots.indices {
                var slot = templates[i].slots[j]
                if let row = byID[slot.defaultExerciseID] { slot.defaultExercise.archivedAt = row.archivedAt }
                for k in slot.exerciseOptions.indices {
                    if let row = byID[slot.exerciseOptions[k].exerciseID] {
                        slot.exerciseOptions[k].exercise.archivedAt = row.archivedAt
                    }
                }
                templates[i].slots[j] = slot
            }
        }
    }
}

extension WorkoutTemplate {
    mutating func apply(_ exercise: TemplateExerciseSummary) {
        for i in slots.indices {
            if slots[i].defaultExerciseID == exercise.id { slots[i].defaultExercise = exercise }
            for j in slots[i].exerciseOptions.indices where slots[i].exerciseOptions[j].exerciseID == exercise.id {
                var option = slots[i].exerciseOptions[j]
                if option.exercise.loadType != exercise.loadType {
                    option.plannedWorkingLoadValue = nil
                    option.plannedSessionSets = []
                }
                option.exercise = exercise
                slots[i].exerciseOptions[j] = option
            }
        }
    }
}

// Write the editable library and its upload queue as one SwiftData document.
// Only the main actor changes this document. Always re-read after a network await.
@MainActor
final class LibrarySync: ObservableObject {
    static let shared = LibrarySync()
    let store: WorkoutConfigurationStore
    @Published private(set) var revision = 0
    private var draining = false
    private let uploadPlan: (PlanChange.Action) async throws -> [WorkoutTemplate]
    private let upload: (ExerciseChange) async throws -> Exercise

    init(store: WorkoutConfigurationStore = .live,
         uploadPlan: @escaping (PlanChange.Action) async throws -> [WorkoutTemplate] = {
             try await WorkoutTemplateAPIClient.live.uploadPlan($0)
         },
         upload: @escaping (ExerciseChange) async throws -> Exercise = { try await ExerciseAPIClient.live.upload($0) }) {
        self.store = store
        self.uploadPlan = uploadPlan
        self.upload = upload
    }

    func snapshot() throws -> WorkoutConfigurationSnapshot {
        try store.load() ?? .init(templates: [], exercises: [])
    }

    func commit(_ snapshot: WorkoutConfigurationSnapshot) throws {
        try store.save(snapshot)
        revision += 1
    }

    func setArchived(_ archived: Bool, exercise: Exercise) throws {
        var state = try snapshot()
        guard let index = state.exercises.firstIndex(where: { $0.id == exercise.id }),
              (state.exercises[index].archivedAt != nil) != archived,
              !archived || state.exerciseChanges?.contains(where: {
                  $0.exercise.id == exercise.id && ($0.invalid || $0.conflict != nil)
              }) != true
        else { throw ExerciseAPIError.conflict }
        var row = state.exercises[index]
        row.archivedAt = archived ? Date.now.apiTimestamp : nil
        state.exerciseChanges = (state.exerciseChanges ?? []) + [ExerciseChange(exercise: row, isNew: false, archiveOnly: true)]
        state.exercises[index] = row
        state.refreshArchiveFlags()
        try commit(state)
    }

    func retryArchive(_ change: ExerciseChange) throws {
        var state = try snapshot()
        guard let remote = change.conflict, change.archiveOnly == true,
              let index = state.exerciseChanges?.firstIndex(of: change) else { throw ExerciseAPIError.conflict }
        state.exerciseChanges?[index].exercise.lockVersion = remote.lockVersion
        state.exerciseChanges?[index].conflict = nil
        try commit(state)
    }

    func save(_ form: ExerciseFormState, editing original: Exercise? = nil, id: UUID = UUID(),
              resolving conflict: Exercise? = nil, with workout: ActiveWorkoutState? = nil) throws -> Exercise {
        var state = try snapshot()
        let payload = form.payload(lockVersion: nil)
        guard form.canSave else { throw ExerciseAPIError.invalid }
        if let link = payload.externalURL {
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { throw ExerciseAPIError.invalid }
        }
        let key = original?.id ?? id
        var queue = state.exerciseChanges ?? []
        let previous = queue.first { $0.exercise.id == key }
        guard previous?.archiveOnly != true || previous?.conflict == nil,
              previous?.conflict == conflict, conflict?.archivedAt == nil else { throw ExerciseAPIError.conflict }
        if conflict != nil || previous?.invalid == true { queue.removeAll { $0.exercise.id == key } }
        let current = state.exercises.first { $0.id == key }
        guard current?.archivedAt == nil else { throw ExerciseAPIError.conflict }
        let timestamp = Date.now.apiTimestamp
        var row = original ?? Exercise(id: key, name: "", primaryMuscleGroup: "", secondaryMuscleGroups: [],
                                       loadType: .lb, createdAt: timestamp, updatedAt: timestamp, lockVersion: 0)
        if let original, let current, current.lockVersion != original.lockVersion,
           ExerciseFormState(exercise: current) == ExerciseFormState(exercise: original) {
            row.lockVersion = current.lockVersion
        }
        if let conflict { row.lockVersion = conflict.lockVersion }
        row.name = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)
        row.primaryMuscleGroup = payload.primaryMuscleGroup
        row.secondaryMuscleGroups = payload.secondaryMuscleGroups
        row.loadType = payload.loadType
        row.externalURL = payload.externalURL
        row.notes = payload.notes
        row.updatedAt = timestamp
        let creating = conflict == nil && (original == nil || (previous?.invalid == true && previous?.isNew == true))
        queue.append(ExerciseChange(exercise: row, isNew: creating))
        state.exerciseChanges = queue
        state.apply(row)
        if let workout {
            try store.save(state, with: workout)
            revision += 1
        } else {
            try commit(state)
        }
        return row
    }

    func retry() async {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        var blocked = Set<UUID>()
        do {
            while !Task.isCancelled {
                let queue = try snapshot().exerciseChanges ?? []
                guard let change = queue.first(where: { !blocked.contains($0.exercise.id) }) else { break }
                let key = change.exercise.id
                if change.archiveOnly == true, change.exercise.archivedAt != nil,
                   !queue.contains(where: { $0.exercise.id == key && $0.archiveOnly == true && $0.exercise.archivedAt == nil }),
                   try store.hasPendingSwap(to: key) {
                    blocked.insert(key)
                    continue
                }
                if change.conflict != nil || change.invalid {
                    blocked.insert(key)
                    continue
                }
                let response: Exercise?
                do { response = try await upload(change) }
                catch ExerciseAPIError.invalid { response = nil }
                var state = try snapshot()
                guard var pending = state.exerciseChanges,
                      let index = pending.firstIndex(where: { $0.id == change.id }) else { continue }
                if let response, response.id == key,
                   (response.archivedAt == nil) == (change.exercise.archivedAt == nil),
                   change.archiveOnly == true || ExerciseChange(exercise: response, isNew: change.isNew).payload.withoutVersion ==
                    change.payload.withoutVersion {
                    pending.remove(at: index)
                    if let next = pending.firstIndex(where: { $0.exercise.id == key }) {
                        pending[next].exercise.lockVersion = response.lockVersion
                    } else if change.archiveOnly == true,
                              let i = state.exercises.firstIndex(where: { $0.id == key }) {
                        state.exercises[i] = response
                        state.refreshArchiveFlags()
                    } else {
                        state.apply(response)
                    }
                } else {
                    pending[index].conflict = response
                    pending[index].invalid = response == nil
                    blocked.insert(key)
                }
                state.exerciseChanges = pending
                try commit(state)
            }
            while !Task.isCancelled {
                let state = try snapshot()
                guard let change = state.planChanges?.first, state.planConflict == nil else { return }
                if case .save(let edit) = change.action {
                    if change.removedOptionIDs != nil,
                       try store.workoutsForSync().contains(where: change.waitsForSwaps) { return }
                    let ids = Set(edit.workout_template.slots.flatMap { $0.exerciseOptions.map(\.exerciseID) })
                    guard !(state.exerciseChanges ?? []).contains(where: { $0.isNew && ids.contains($0.exercise.id) }) else { return }
                }
                do {
                    let saved = try await uploadPlan(change.action)
                    var current = try snapshot()
                    current.acknowledge(change, saved: saved)
                    try commit(current)
                } catch WorkoutTemplateAPIError.rejected(let status) where [409, 422].contains(status) {
                    var current = try snapshot()
                    current.planConflict = change.id
                    try commit(current)
                    return
                }
            }
        } catch {
            // Transient connection or storage failure. The durable entry is still pending.
        }
    }
}

private extension ExercisePayload {
    var withoutVersion: ExercisePayload {
        var value = self
        value.lockVersion = nil
        return value
    }
}
