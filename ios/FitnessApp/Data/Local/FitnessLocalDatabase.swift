import Foundation
import SwiftData

@Model
final class LocalDocument {
    @Attribute(.unique) var key: String
    var data: Data

    init(key: String, data: Data) {
        self.key = key
        self.data = data
    }
}

final class FitnessLocalDatabase: @unchecked Sendable {
    static let shared: FitnessLocalDatabase = {
        do {
            return try FitnessLocalDatabase()
        } catch {
            fatalError("Could not initialize local storage: \(error)")
        }
    }()

    private let container: ModelContainer
    private let lock = NSLock()

    init(isStoredInMemoryOnly: Bool = false) throws {
        let schema = Schema([LocalDocument.self])
        let configuration = ModelConfiguration(
            "FitnessLocal",
            schema: schema,
            isStoredInMemoryOnly: isStoredInMemoryOnly
        )
        container = try ModelContainer(for: schema, configurations: [configuration])
    }

    func data(forKey key: String) throws -> Data? {
        try withLock {
            let context = ModelContext(container)
            var descriptor = FetchDescriptor<LocalDocument>(
                predicate: #Predicate { document in
                    document.key == key
                }
            )
            descriptor.fetchLimit = 1
            return try context.fetch(descriptor).first?.data
        }
    }

    func data(forKeysWithPrefix prefix: String) throws -> [Data] {
        try withLock {
            let context = ModelContext(container)
            let descriptor = FetchDescriptor<LocalDocument>(
                predicate: #Predicate { $0.key.starts(with: prefix) }
            )
            return try context.fetch(descriptor).map(\.data)
        }
    }

    func renameValue(forKey oldKey: String, to newKey: String) throws {
        try withLock {
            let context = ModelContext(container)
            let source = FetchDescriptor<LocalDocument>(predicate: #Predicate { $0.key == oldKey })
            guard let document = try context.fetch(source).first else { return }
            let destination = FetchDescriptor<LocalDocument>(predicate: #Predicate { $0.key == newKey })
            guard try context.fetchCount(destination) == 0 else {
                throw CocoaError(.fileWriteFileExists)
            }
            document.key = newKey
            try context.save()
        }
        HomeWidgetPublisher.noteLocalCommit(database: self, keys: [oldKey, newKey])
    }

    func save(_ data: Data, forKey key: String) throws {
        try save([key: data])
    }

    func save(_ documents: [String: Data]) throws {
        try withLock {
            let context = ModelContext(container)
            for (key, data) in documents {
                var descriptor = FetchDescriptor<LocalDocument>(
                    predicate: #Predicate { document in
                        document.key == key
                    }
                )
                descriptor.fetchLimit = 1

                if let document = try context.fetch(descriptor).first {
                    document.data = data
                } else {
                    context.insert(LocalDocument(key: key, data: data))
                }
            }
            try context.save()
        }
        HomeWidgetPublisher.noteLocalCommit(database: self, keys: documents.keys)
        if self === Self.shared, documents.keys.contains(where: {
            $0.hasPrefix("rest_days:") || $0.hasPrefix(RoutineJournalStore.prefix) ||
            $0.hasPrefix(ActiveWorkoutStore.prefix) || $0 == ActiveWorkoutStore.historyKey
        }) {
            Task { @MainActor in
                if DailyCheckIn.shared.enabled { DailyCheckIn.shared.refresh() }
            }
        }
    }

    func deleteValue(forKey key: String) throws {
        try withLock {
            let context = ModelContext(container)
            try context.delete(model: LocalDocument.self, where: #Predicate { document in
                document.key == key
            })
            try context.save()
        }
        HomeWidgetPublisher.noteLocalCommit(database: self, keys: [key])
        if self === Self.shared, key.hasPrefix(ActiveWorkoutStore.prefix) {
            Task { @MainActor in
                if DailyCheckIn.shared.enabled { DailyCheckIn.shared.refresh() }
            }
        }
    }

    private func withLock<Result>(_ operation: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer {
            lock.unlock()
        }
        return try operation()
    }
}
