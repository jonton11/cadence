import Foundation
import HealthKit

struct HealthSampleBatch: Equatable, Sendable {
    var metrics: [HealthMetricUpload]
    var deletedMetricIDs: [UUID]
    var nextAnchor: Data?
    var hasMore: Bool
}

struct HealthKitClient: Sendable {
    var isAvailable: @Sendable () -> Bool
    var requestAuthorization: @Sendable () async throws -> Void
    var changes: @Sendable (HealthMetricKind, Data?, Date?) async throws -> HealthSampleBatch

    var requestNutrition: @Sendable () async throws -> Void = {}

    static let live: HealthKitClient = {
        let reader = HealthKitReader()
        return HealthKitClient(
            isAvailable: { HKHealthStore.isHealthDataAvailable() },
            requestAuthorization: { try await reader.requestAuthorization(for: HealthMetricKind.standard) },
            changes: { kind, anchor, start in
                try await reader.changes(for: kind, anchorData: anchor, start: start)
            },
            requestNutrition: { try await reader.requestAuthorization(for: HealthMetricKind.nutrition) }
        )
    }()
}

private final class HealthKitReader: @unchecked Sendable {
    private static let batchLimit = 500

    private let healthStore = HKHealthStore()

    func requestAuthorization(for kinds: [HealthMetricKind]) async throws {
        let readTypes = Set(kinds.map(sampleType))
        try await healthStore.requestAuthorization(toShare: [], read: readTypes)
    }

    func changes(for kind: HealthMetricKind, anchorData: Data?, start: Date?) async throws -> HealthSampleBatch {
        let anchor = try anchorData.flatMap {
            try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0)
        }

        let predicate = start.map {
            HKQuery.predicateForSamples(withStart: $0, end: nil, options: .strictStartDate)
        }
        let query = HKAnchoredObjectQueryDescriptor(
            predicates: [.sample(type: sampleType(for: kind), predicate: predicate)],
            anchor: anchor,
            limit: Self.batchLimit
        )
        let result = try await query.result(for: healthStore)
        try Task.checkCancellation()
        return HealthSampleBatch(
            metrics: try result.addedSamples.compactMap { try normalizedMetric(from: $0, kind: kind) },
            deletedMetricIDs: result.deletedObjects.map(\.uuid),
            nextAnchor: try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true),
            hasMore: result.addedSamples.count + result.deletedObjects.count == Self.batchLimit
        )
    }

    private func sampleType(for kind: HealthMetricKind) -> HKSampleType {
        switch kind {
        case .bodyWeight:
            HKObjectType.quantityType(forIdentifier: .bodyMass)!
        case .bodyFatPercentage:
            HKObjectType.quantityType(forIdentifier: .bodyFatPercentage)!
        case .steps:
            HKObjectType.quantityType(forIdentifier: .stepCount)!
        case .activeEnergy:
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!
        case .dietaryEnergy: HKQuantityType(.dietaryEnergyConsumed)
        case .protein: HKQuantityType(.dietaryProtein)
        case .carbohydrates: HKQuantityType(.dietaryCarbohydrates)
        case .totalFat: HKQuantityType(.dietaryFatTotal)
        case .sleepDuration:
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!
        case .restingHeartRate:
            HKObjectType.quantityType(forIdentifier: .restingHeartRate)!
        }
    }

    private func normalizedMetric(from sample: HKSample, kind: HealthMetricKind) throws -> HealthMetricUpload? {
        let value: Double

        if kind == .sleepDuration {
            guard let categorySample = sample as? HKCategorySample,
                  let sleepValue = HKCategoryValueSleepAnalysis(rawValue: categorySample.value),
                  Self.asleepValues.contains(sleepValue) else {
                return nil
            }
            value = sample.endDate.timeIntervalSince(sample.startDate) / 60
        } else {
            guard let quantitySample = sample as? HKQuantitySample else {
                return nil
            }
            value = normalizedValue(from: quantitySample, kind: kind)
        }

        return HealthMetricUpload(
            id: sample.uuid,
            kind: kind,
            value: value,
            unit: kind.unit,
            startedAt: Self.serialize(sample.startDate),
            endedAt: Self.serialize(sample.endDate)
        )
    }

    private func normalizedValue(from sample: HKQuantitySample, kind: HealthMetricKind) -> Double {
        switch kind {
        case .bodyWeight:
            sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
        case .bodyFatPercentage:
            sample.quantity.doubleValue(for: .percent()) * 100
        case .steps:
            sample.quantity.doubleValue(for: .count())
        case .protein, .carbohydrates, .totalFat:
            sample.quantity.doubleValue(for: .gram())
        case .activeEnergy, .dietaryEnergy:
            sample.quantity.doubleValue(for: .kilocalorie())
        case .restingHeartRate:
            sample.quantity.doubleValue(for: .count().unitDivided(by: .minute()))
        case .sleepDuration:
            0
        }
    }

    private static let asleepValues: Set<HKCategoryValueSleepAnalysis> = [
        .asleepUnspecified,
        .asleepCore,
        .asleepDeep,
        .asleepREM
    ]

    private static func serialize(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
