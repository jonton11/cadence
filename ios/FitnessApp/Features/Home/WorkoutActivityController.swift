import ActivityKit
import Foundation
import UIKit

typealias WorkoutActivity = ActivityKit.Activity<WorkoutActivityAttributes>

extension WorkoutActivityAttributes.ContentState {
    init(session: WorkoutSession, store: ActiveWorkoutStore, now: Date) {
        let next = SetEntry.next(in: session, history: store.recentWorkouts())
        let counts = HomeWidgetPlan.setCounts(session)
        self.init(target: next?.widgetTarget, completed: counts.completed, total: counts.total,
                  restEnd: next == nil ? nil : store.rest(for: session, at: now)?.endsAt)
    }
}

// One serialized writer. A change arriving during an ActivityKit await replaces
// the pending request, including an offline finish or sign-out.
@MainActor
final class WorkoutActivityController {
    static let shared = WorkoutActivityController()

    struct Plan: Equatable {
        let keep: String?
        let end: [String]
        let start: Bool

        init(sessionID: UUID?, existing: [(id: String, session: UUID)], lastRequested: UUID?) {
            let match = existing.first { $0.session == sessionID }?.id
            keep = match
            end = existing.compactMap { $0.id == match ? nil : $0.id }
            start = sessionID != nil && match == nil && lastRequested != sessionID
        }
    }

    private var updating = false
    private var pending = false
    private var desired: WorkoutSession?
    // Do not recreate a Live Activity that was swiped away.
    private let lastKey = "cadence.live.lastSession"

    func refresh() {
        do {
            guard try APICredentialsStorage.load() != nil,
                  APICredentialsStorage.rememberedUser != nil,
                  ActivityAuthorizationInfo().areActivitiesEnabled else { return stop() }
            schedule(try ActiveWorkoutStore.live.loadActive()?.session)
        } catch {
            // A transient read failure must not discard the current activity.
        }
    }

    func stop() { schedule(nil) }

    private func schedule(_ session: WorkoutSession?) {
        desired = session
        pending = true
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            while pending {
                pending = false
                await reconcile(desired)
            }
        }
    }

    // ActivityKit handles are not Sendable. Resolve them on the executor
    // making the asynchronous call and pass only IDs and immutable content.
    nonisolated private static func end(id: String) async {
        await WorkoutActivity.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    nonisolated private static func update(id: String, content: ActivityContent<WorkoutActivityAttributes.ContentState>) async {
        await WorkoutActivity.activities.first { $0.id == id }?.update(content)
    }

    private func reconcile(_ session: WorkoutSession?) async {
        let defaults = UserDefaults.standard
        let activities = WorkoutActivity.activities
        let plan = Plan(sessionID: session?.id, existing: activities.map { ($0.id, $0.attributes.sessionID) },
                        lastRequested: defaults.string(forKey: lastKey).flatMap(UUID.init))
        for id in plan.end { await Self.end(id: id) }
        guard !pending else { return }
        guard let session else {
            defaults.removeObject(forKey: lastKey)
            return
        }
        let state = WorkoutActivityAttributes.ContentState(session: session, store: .live, now: .now)
        let content = ActivityContent(state: state, staleDate: state.restEnd)
        if let current = activities.first(where: { $0.id == plan.keep }) {
            if current.content.state != state { await Self.update(id: current.id, content: content) }
        } else if plan.start && UIApplication.shared.applicationState == .active {
            let attributes = WorkoutActivityAttributes(sessionID: session.id, workout: session.workoutTemplateName)
            if (try? WorkoutActivity.request(attributes: attributes, content: content, pushType: nil)) != nil {
                defaults.set(session.id.uuidString, forKey: lastKey)
            }
        }
    }
}
