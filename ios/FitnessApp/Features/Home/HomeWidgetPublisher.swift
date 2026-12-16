import Foundation
import WidgetKit

struct HomeWidgetLibraryCue: Codable, Equatable {
    var libraryReady: Bool
    var suggestionTemplateID: UUID?
}

enum HomeWidgetPublisher {
    static let cueKey = "home_widget_library_cue"

    static func noteLocalCommit(database: FitnessLocalDatabase) {
        guard database === FitnessLocalDatabase.shared else { return }
        publish(database: database, store: .live)
    }

    static func refreshShared() {
        noteLocalCommit(database: .shared)
    }

    static func clearShared() {
        HomeWidgetStore.live.clear()
        reload()
    }

    static func noteLibrary(ready: Bool, suggestionID: UUID?) {
        guard let data = try? HomeWidgetCoding.encoder.encode(
            HomeWidgetLibraryCue(libraryReady: ready, suggestionTemplateID: suggestionID)
        ) else { return }
        try? FitnessLocalDatabase.shared.save(data, forKey: cueKey)
    }

    static func snapshot(
        accountID: UUID,
        database: FitnessLocalDatabase,
        serverURL: URL?,
        now: Date,
        calendar: Calendar
    ) throws -> HomeWidgetSnapshot {
        let configuration = try WorkoutConfigurationStore(database: database).load()
        let rotation = try WorkoutRotation.load(from: database)
        let active = try ActiveWorkoutStore(database: database, legacyFileURL: nil).loadActive()
        let journal = try RoutineJournalStore(
            database: database,
            key: RoutineJournalStore.storageKey(server: serverURL)
        ).load()
        let cue = try database.data(forKey: cueKey).flatMap {
            try? HomeWidgetCoding.decoder.decode(HomeWidgetLibraryCue.self, from: $0)
        }
        return HomeWidgetPlan.make(
            accountID: accountID,
            active: active,
            rotation: rotation,
            templates: configuration?.templates ?? [],
            libraryReady: cue?.libraryReady ?? false,
            suggestionTemplateID: cue?.suggestionTemplateID,
            journal: journal,
            now: now,
            calendar: calendar
        )
    }

    private static func publish(database: FitnessLocalDatabase, store: HomeWidgetStore) {
        do {
            guard (try APICredentialsStorage.load()) != nil,
                  let account = APICredentialsStorage.rememberedUser else {
                store.clear()
                reload()
                return
            }
            let snapshot = try snapshot(
                accountID: account.id,
                database: database,
                serverURL: APICredentialsStorage.rememberedServer,
                now: .now,
                calendar: .current
            )
            try store.write(snapshot)
            reload()
        } catch {
            // A widget refresh must not block the local save that already succeeded.
        }
    }

    private static func reload() {
        Task { @MainActor in
            WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetKind.workout)
            WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetKind.routine)
        }
    }
}
