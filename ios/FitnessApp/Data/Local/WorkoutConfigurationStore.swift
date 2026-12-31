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
}
