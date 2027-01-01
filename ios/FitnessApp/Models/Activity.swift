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
        case oura
        case manualActivityID = "manual_activity_id"
    }
}

enum ActivityKind: String, Codable, CaseIterable, Identifiable {
    case restDay = "rest_day"
    case basketball
    case recovery
    case other

    var id: Self {
        self
    }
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

    var kind: ActivityKind { workoutType == "Basketball" ? .basketball : .other }

    var summary: String {
        var parts = ["Oura", "\((durationSeconds / 60).rounded().formatted()) min"]
        if let averageBPM { parts.append("\(averageBPM.rounded().formatted()) bpm") }
        return parts.joined(separator: " · ")
    }
}
