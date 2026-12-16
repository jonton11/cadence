import Foundation

enum HealthMetricKind: String, Codable, CaseIterable, Sendable {
    case bodyWeight = "body_weight"
    case bodyFatPercentage = "body_fat_percentage"
    case steps
    case activeEnergy = "active_energy"
    case sleepDuration = "sleep_duration"
    case restingHeartRate = "resting_heart_rate"

    case dietaryEnergy = "dietary_energy"
    case protein
    case carbohydrates
    case totalFat = "total_fat"

    static let nutrition: [Self] = [.dietaryEnergy, .protein, .carbohydrates, .totalFat]
    static let standard = allCases.filter { !nutrition.contains($0) }

    var title: String {
        switch self {
        case .bodyWeight: "Body weight"
        case .bodyFatPercentage: "Body fat"
        case .steps: "Steps"
        case .activeEnergy: "Active energy"
        case .sleepDuration: "Sleep"
        case .restingHeartRate: "Resting heart rate"
        case .dietaryEnergy: "Calories consumed"
        case .protein: "Protein"
        case .carbohydrates: "Carbohydrates"
        case .totalFat: "Total fat"
        }
    }

    var unit: String {
        switch self {
        case .bodyWeight:
            "kg"
        case .bodyFatPercentage:
            "percent"
        case .steps:
            "count"
        case .protein, .carbohydrates, .totalFat:
            "g"
        case .activeEnergy, .dietaryEnergy:
            "kcal"
        case .sleepDuration:
            "minutes"
        case .restingHeartRate:
            "bpm"
        }
    }
}

struct HealthMetricUpload: Codable, Equatable, Sendable {
    var id: UUID
    var kind: HealthMetricKind
    var value: Double
    var unit: String
    var startedAt: String
    var endedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case value
        case unit
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }
}

struct HealthMetric: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var kind: HealthMetricKind
    var value: Double
    var unit: String
    var startedAt: String
    var endedAt: String
    var source: String
    var createdAt: String
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case value
        case unit
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case source
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct HealthMetricIngestionResult: Equatable, Sendable {
    var metrics: [HealthMetric]
    var createdCount: Int
    var replayedCount: Int
    var deletedCount: Int
}
