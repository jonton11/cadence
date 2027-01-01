import Foundation

struct WorkoutConfigurationStore: Sendable {
    var load: @Sendable () throws -> WorkoutConfigurationSnapshot?
    var save: @Sendable (WorkoutConfigurationSnapshot) throws -> Void
    private var database: FitnessLocalDatabase?

    static let live = WorkoutConfigurationStore(database: .shared)

    init(
        load: @escaping @Sendable () throws -> WorkoutConfigurationSnapshot?,
        save: @escaping @Sendable (WorkoutConfigurationSnapshot) throws -> Void
    ) {
        self.load = load
        self.save = save
    }

    init(database: FitnessLocalDatabase) {
        self.database = database
        load = {
            guard let data = try database.data(forKey: WorkoutConfigurationSnapshot.storageKey) else {
                return nil
            }
            return try JSONDecoder().decode(WorkoutConfigurationSnapshot.self, from: data)
        }
        save = { snapshot in
            try database.save(
                JSONEncoder().encode(snapshot),
                forKey: WorkoutConfigurationSnapshot.storageKey
            )
        }
    }

    func workoutsForSync() throws -> [ActiveWorkoutState] {
        guard let database else { return [] }
        let store = ActiveWorkoutStore(database: database, legacyFileURL: nil)
        return try store.pendingWorkouts() + [store.loadActive()].compactMap { $0 }
    }

    // The swap API requires an active exercise. Let any earlier swaps reach
    // the server before hiding it there, even for workouts finished offline.
    func hasPendingSwap(to id: UUID) throws -> Bool {
        try workoutsForSync().contains { state in
            state.session.exercises.contains { $0.selectedExerciseID == id && state.pendingSwapIDs.contains($0.id) }
        }
    }

    // Never persist a new unit without also queuing the corresponding session snapshot.
    func save(_ library: WorkoutConfigurationSnapshot, with workout: ActiveWorkoutState) throws {
        guard let database else { throw CocoaError(.fileWriteUnknown) }
        try database.save([
            WorkoutConfigurationSnapshot.storageKey: JSONEncoder().encode(library),
            ActiveWorkoutStore.key(workout.session.id): JSONEncoder().encode(workout)
        ])
    }
}

struct WorkoutConfigurationSnapshot: Codable, Equatable {
    static let storageKey = "workout_configuration"

    var templates: [WorkoutTemplate]
    var exercises: [Exercise]
    var exerciseChanges: [ExerciseChange]?
    var planChanges: [PlanChange]?
    var planConflict: UUID?

    var activeExercises: [Exercise] { exercises.filter { $0.archivedAt == nil } }
    var activeTemplates: [WorkoutTemplate] { templates.filter { $0.archivedAt == nil } }
    var hasPending: Bool { exerciseChanges?.isEmpty == false || planChanges?.isEmpty == false }
}
