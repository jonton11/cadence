import Foundation

struct Activity: Codable, Equatable, Identifiable {
    let id: UUID
    var kind: ActivityKind
    var startedAt: String
    var endedAt: String?
    var notes: String?
    var focusTags: [String]
    var source: ActivitySource
    var createdAt: String
    var updatedAt: String
    var oura: OuraWorkout?
    var manualActivityID: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case notes
        case focusTags = "focus_tags"
        case source
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case oura = "workout"
        case manualActivityID = "manual_activity_id"
    }
}

// The form offers the existing manual choices. HealthKit can supply any kind.
struct ActivityKind: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    static let restDay = Self(rawValue: "rest_day")
    static let basketball = Self(rawValue: "basketball")
    static let recovery = Self(rawValue: "recovery")
    static let other = Self(rawValue: "other")
    static let manualChoices: [Self] = [.restDay, .basketball, .recovery, .other]

    var matchable: Bool { self != .restDay && self != .recovery && self != .other }
}

enum ActivitySource: String, Codable {
    case manual
    case oura
}

struct ActivityCreatePayload: Codable, Equatable {
    var id: UUID
    var kind: ActivityKind
    var startedAt: String
    var endedAt: String?
    var notes: String?
    var focusTags: [String]
    var oura: OuraWorkout?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case notes
        case focusTags = "focus_tags"
    }
}

struct ActivityPage: Equatable {
    var activities: [Activity]
    var limit: Int
    var offset: Int
    var total: Int

    var nextOffset: Int {
        offset + activities.count
    }

    var hasNextPage: Bool {
        !activities.isEmpty && nextOffset < total
    }
}

struct OuraWorkout: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    var workoutType: String
    var startedAt: String
    var endedAt: String
    var durationSeconds: Double
    var averageBPM: Double?
    var activeKcal: Double?
    var distanceM: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case workoutType = "workout_type"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationSeconds = "duration_seconds"
        case averageBPM = "average_bpm"
        case activeKcal = "active_kcal"
        case distanceM = "distance_m"
    }

    var kind: ActivityKind {
        ActivityKind(rawValue: workoutType.lowercased().replacingOccurrences(of: " ", with: "_"))
    }

    var summary: String {
        var parts = ["Oura", "\((durationSeconds / 60).rounded().formatted()) min"]
        if let averageBPM { parts.append("\(averageBPM.rounded().formatted()) bpm") }
        return parts.joined(separator: " · ")
    }
}
