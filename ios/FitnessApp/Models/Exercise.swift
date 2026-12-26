import Foundation

struct Exercise: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var primaryMuscleGroup: String
    var secondaryMuscleGroups: [String]
    var loadType: LoadType
    var notes: String?
    var externalURL: String?
    var archivedAt: String?
    var createdAt: String
    var updatedAt: String
    var lockVersion: Int

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case primaryMuscleGroup = "primary_muscle_group"
        case secondaryMuscleGroups = "secondary_muscle_groups"
        case loadType = "load_type"
        case notes
        case externalURL = "external_url"
        case archivedAt = "archived_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lockVersion = "lock_version"
    }
}

enum LoadType: String, CaseIterable, Codable, Identifiable {
    case lb
    case kg
    case machineStack = "machine_stack"
    case plateCount = "plate_count"
    case bodyweight
    case bodyweightPlusAdded = "bodyweight_plus_added"
    case assisted
    case none

    var id: String { rawValue }

    func detail(muscleGroup: String) -> String {
        muscleGroup.isEmpty ? label : "\(muscleGroup) · \(label)"
    }

    var label: String {
        switch self {
        case .lb:
            "Pounds"
        case .kg:
            "Kilograms"
        case .machineStack:
            "Machine stack"
        case .plateCount:
            "Plate count"
        case .bodyweight:
            "Bodyweight"
        case .bodyweightPlusAdded:
            "Bodyweight plus added"
        case .assisted:
            "Assisted"
        case .none:
            "None"
        }
    }
}

struct ExercisePayload: Codable, Equatable {
    var name: String
    var primaryMuscleGroup: String
    var secondaryMuscleGroups: [String]
    var loadType: LoadType
    var notes: String?
    var externalURL: String?
    var lockVersion: Int?

    // Send explicit nulls so clearing optional fields also clears them on the Mac.
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(name, forKey: .name)
        try fields.encode(primaryMuscleGroup, forKey: .primaryMuscleGroup)
        try fields.encode(secondaryMuscleGroups, forKey: .secondaryMuscleGroups)
        try fields.encode(loadType, forKey: .loadType)
        try fields.encode(notes, forKey: .notes)
        try fields.encode(externalURL, forKey: .externalURL)
        try fields.encodeIfPresent(lockVersion, forKey: .lockVersion)
    }

    enum CodingKeys: String, CodingKey {
        case name
        case primaryMuscleGroup = "primary_muscle_group"
        case secondaryMuscleGroups = "secondary_muscle_groups"
        case loadType = "load_type"
        case notes
        case externalURL = "external_url"
        case lockVersion = "lock_version"
    }
}
