import ActivityKit
import Foundation

struct WorkoutActivityAttributes: ActivityAttributes {
    let sessionID: UUID
    let workout: String

    struct ContentState: Codable, Hashable {
        let target: HomeWidgetSnapshot.NextSet?
        let completed: Int
        let total: Int
        let restEnd: Date?
    }
}
