import Foundation

struct Routine: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var notes: String?
    var archivedAt: String?
    var items: [RoutineItem]
    var createdAt: String
    var updatedAt: String
    var lockVersion: Int

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case notes
        case archivedAt = "archived_at"
        case items
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lockVersion = "lock_version"
    }
}

struct RoutineItem: Codable, Equatable, Identifiable {
    let id: UUID
    var position: Int
    var exerciseID: UUID
    var exercise: Exercise
    var targetMode: RoutineTargetMode
    var sets: Int?
    var targetReps: Int?
    var targetDurationSeconds: Int?
    var notesOverride: String?
    var createdAt: String
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case position
        case exerciseID = "exercise_id"
        case exercise
        case targetMode = "target_mode"
        case sets
        case targetReps = "target_reps"
        case targetDurationSeconds = "target_duration_seconds"
        case notesOverride = "notes_override"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

enum RoutineTargetMode: String, Codable {
    case completionOnly = "completion_only"
    case reps
    case duration
    case loadOptional = "load_optional"
}

struct RoutineSession: Codable, Equatable, Identifiable {
    let id: UUID
    var routineID: UUID?
    var routineName: String
    var status: RoutineSessionStatus
    var startedAt: String
    var completedAt: String?
    var items: [RoutineSessionItem]
    var createdAt: String
    var updatedAt: String
    var lockVersion: Int

    enum CodingKeys: String, CodingKey {
        case id
        case routineID = "routine_id"
        case routineName = "routine_name"
        case status
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case items
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lockVersion = "lock_version"
    }
}

struct RoutineSessionItem: Codable, Equatable, Identifiable {
    let id: UUID
    var routineItemID: UUID?
    var exerciseID: UUID?
    var position: Int
    var exerciseName: String
    var targetMode: RoutineTargetMode
    var sets: Int?
    var targetReps: Int?
    var targetDurationSeconds: Int?
    var notes: String?
    var completedAt: String?
    var lockVersion: Int
    var setResults: [String: RoutineSetResult]?

    var isCompleted: Bool {
        completedAt != nil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case routineItemID = "routine_item_id"
        case exerciseID = "exercise_id"
        case position
        case exerciseName = "exercise_name"
        case targetMode = "target_mode"
        case sets
        case targetReps = "target_reps"
        case targetDurationSeconds = "target_duration_seconds"
        case notes
        case completedAt = "completed_at"
        case setResults = "set_results"
        case lockVersion = "lock_version"
    }
}

enum RoutineSessionStatus: String, Codable {
    case active
    case completed
}

extension RoutineSessionItem {
    // A checked legacy item has no recorded values. Keep that distinction.
    var usesSets: Bool {
        targetMode != .completionOnly && (!isCompleted || setResults != nil)
    }

    func skippingRemaining(unit: LoadType) -> [String: RoutineSetResult] {
        var results = setResults ?? [:]
        let recordedUnit = results.values.first?.unit ?? unit
        for number in 1...setCount where results[String(number)] == nil {
            results[String(number)] = RoutineSetResult(value: nil, load: nil, unit: recordedUnit)
        }
        return results
    }

    var setCount: Int { targetMode == .completionOnly ? 1 : max(1, sets ?? 1) }
    var loggedCount: Int { setResults?.count ?? (isCompleted ? setCount : 0) }
    var unit: String { targetMode == .duration ? "sec" : "reps" }
    var target: Int? { targetMode == .duration ? targetDurationSeconds : targetReps }
}

extension RoutineSession {
    var resultSummary: String {
        let count = items.count
        let label = "\(count) \(count == 1 ? "exercise" : "exercises")"
        guard items.contains(where: { $0.setResults != nil }) else { return label }
        let logged = items.compactMap(\.setResults).flatMap(\.values).filter { $0.skipped != true }.count
        return "\(label) · \(logged) \(logged == 1 ? "set" : "sets") logged"
    }

    var totalSets: Int { items.reduce(0) { $0 + $1.setCount } }
    var loggedSets: Int { items.reduce(0) { $0 + $1.loggedCount } }
    var progressLabel: String {
        let skipped = items.reduce(0) { $0 + ($1.setResults?.values.filter { $0.skipped == true }.count ?? 0) }
        if skipped > 0 { return "\(loggedSets - skipped) of \(totalSets) sets · \(skipped) skipped" }
        return items.contains { $0.targetMode != .completionOnly }
            ? "\(loggedSets) of \(totalSets) sets"
            : "\(loggedSets) of \(totalSets) complete"
    }
}

struct RoutineSetResult: Codable, Equatable {
    let value: Int?
    let skipped: Bool?
    let load: Double?
    let unit: LoadType

    init(value: Int?, load: Double?, unit: LoadType) {
        self.skipped = value == nil ? true : nil
        self.value = value
        self.load = load
        self.unit = unit
    }

    init(from decoder: Decoder) throws {
        if let count = try? decoder.singleValueContainer().decode(Int.self) {
            self.init(value: count, load: nil, unit: .none)
            return
        }
        let row = try decoder.container(keyedBy: CodingKeys.self)
        let skipped = try row.decodeIfPresent(Bool.self, forKey: .skipped) == true
        try self.init(value: skipped ? nil : row.decode(Int.self, forKey: .value),
                      load: row.decodeIfPresent(Double.self, forKey: .load),
                      unit: row.decode(LoadType.self, forKey: .unit))
    }
}

// A display snapshot only. Routine writes stay in the routine journal and never advance the Split.
extension RoutineSession {
    func workout(in library: [Routine]) -> WorkoutSession {
        let plan = library.first { $0.id == routineID }
        let rows = items.map { item in
            let exercise = plan?.items.first { $0.exerciseID == item.exerciseID }?.exercise
            let unit = item.setResults?.values.first?.unit ?? exercise?.loadType ?? .none
            let target = item.target ?? 0
            let sets = (1...item.setCount).map { number in
                let result = item.setResults?[String(number)]
                let state: WorkoutSessionSetCompletionState
                if let result {
                    state = result.value.map { $0 < max(1, target) ? .attemptedButTargetNotMet : .completed } ?? .notPerformed
                } else {
                    state = item.isCompleted ? .completed : .pending
                }
                // Stable within this exercise across view refreshes and offline replay.
                var bytes = item.id.uuid
                bytes.12 = UInt8(truncatingIfNeeded: number >> 24)
                bytes.13 = UInt8(truncatingIfNeeded: number >> 16)
                bytes.14 = UInt8(truncatingIfNeeded: number >> 8)
                bytes.15 = UInt8(truncatingIfNeeded: number)
                return WorkoutSessionSet(
                    id: UUID(uuid: bytes), position: number, setType: .working,
                    targetRepMin: target, targetRepMax: target, loadStrategy: unit.hasLoad ? .workingLoad : .none,
                    actualReps: result?.value, actualLoadValue: result?.load, completionState: state,
                    completedAt: item.completedAt, lockVersion: item.lockVersion, createdAt: createdAt, updatedAt: updatedAt
                )
            }
            let movementID = item.exerciseID ?? item.id
            return WorkoutSessionExercise(
                id: item.id, workoutTemplateSlotID: item.routineItemID, position: item.position,
                label: item.exerciseName, selectedExerciseID: movementID,
                selectedExercise: .init(id: movementID, name: item.exerciseName, loadType: unit),
                restSeconds: 0, status: item.isCompleted ? .completed : .pending,
                lockVersion: item.lockVersion, createdAt: createdAt, updatedAt: updatedAt, workoutSessionSets: sets
            )
        }
        return WorkoutSession(id: id, workoutTemplateID: routineID ?? id, workoutTemplateName: routineName,
                              status: status == .completed ? .completed : .active, startedAt: startedAt,
                              completedAt: completedAt, createdAt: createdAt, updatedAt: updatedAt,
                              lockVersion: lockVersion, exercises: rows)
    }
}

extension RecentWorkouts {
    // Blend only the exercise history. Split scheduling still sees workouts alone.
    func including(_ routines: [RoutineSession], timed: Bool) -> RecentWorkouts {
        let past = routines.compactMap { routine -> WorkoutSession? in
            var snapshot = routine
            snapshot.items = routine.items.filter {
                ($0.targetMode == .duration) == timed && $0.setResults != nil
            }
            return snapshot.items.isEmpty ? nil : snapshot.workout(in: [])
        }
        return RecentWorkouts(sessions: past + sessions)
    }
}

extension RoutineItem {
    func sessionRow(id rowID: UUID) -> RoutineSessionItem {
        RoutineSessionItem(
            id: rowID, routineItemID: id, exerciseID: exerciseID, position: position,
            exerciseName: exercise.name, targetMode: targetMode, sets: sets,
            targetReps: targetReps, targetDurationSeconds: targetDurationSeconds,
            notes: notesOverride, completedAt: nil, lockVersion: 0
        )
    }
}

extension Routine {
    func preview() -> RoutineSession {
        RoutineSession(id: id, routineID: id, routineName: name, status: .active,
                       startedAt: Date.now.apiTimestamp, items: items.map { $0.sessionRow(id: $0.id) },
                       createdAt: createdAt, updatedAt: updatedAt, lockVersion: lockVersion)
    }
}
