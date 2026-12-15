import HealthKit
import SwiftUI

struct TodayHealth: Equatable, Sendable {
    var steps: Int?
    var sleepMinutes: Int?

    static func read(now: Date = .now, calendar: Calendar = .current) async -> Self {
        guard HKHealthStore.isHealthDataAvailable() else { return Self() }
        let store = HKHealthStore()
        async let count = stepCount(store, from: calendar.startOfDay(for: now), to: now)
        async let minutes = sleep(store, window: sleepWindow(now: now, calendar: calendar))
        return await Self(steps: count, sleepMinutes: minutes)
    }

    private static func stepCount(_ store: HKHealthStore, from start: Date, to end: Date) async -> Int? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let query = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(.stepCount), predicate: predicate),
            options: .cumulativeSum
        )
        guard let result = try? await query.result(for: store),
              let steps = result.sumQuantity()?.doubleValue(for: .count()) else { return nil }
        return Int(steps.rounded())
    }

    static func sleepWindow(now: Date, calendar: Calendar) -> DateInterval? {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
              let start = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: yesterday),
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) else { return nil }
        return DateInterval(start: start, end: min(now, noon))
    }

    private static func sleep(_ store: HKHealthStore, window: DateInterval?) async -> Int? {
        guard let window else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end)
        let query = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: []
        )
        guard let samples = try? await query.result(for: store) else { return nil }
        return minutesAsleep(samples, in: window)
    }

    // Sleep stages and devices can overlap. Count each minute only once.
    static func minutesAsleep(_ samples: [HKCategorySample], in window: DateInterval) -> Int? {
        var cursor = window.start
        var total: TimeInterval = 0
        for sample in samples.sorted(by: { $0.startDate < $1.startDate }) {
            guard let stage = HKCategoryValueSleepAnalysis(rawValue: sample.value),
                  HKCategoryValueSleepAnalysis.allAsleepValues.contains(stage) else { continue }
            let end = min(sample.endDate, window.end)
            let start = max(cursor, sample.startDate)
            if end > start {
                total += end.timeIntervalSince(start)
                cursor = end
            }
        }
        return total > 0 ? Int((total / 60).rounded()) : nil
    }
}

struct TodayHealthTiles: View {
    let health: TodayHealth
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            tile("Steps today", icon: "figure.walk", value: health.steps?.formatted())
            tile("Last night", icon: "bed.double.fill", value: health.sleepMinutes.map { "\($0 / 60)h \($0 % 60)m" })
        }
    }

    private func tile(_ title: String, icon: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(FitnessPalette.accent)
            Text(value ?? "No data")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(value == nil ? FitnessPalette.muted : FitnessPalette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}
