import HealthKit
import SwiftUI

struct TodayHealth: Equatable, Sendable {
    var steps: Int?
    var sleepMinutes: Int?
    var activeCalories: Int?

    static func read(now: Date = .now, calendar: Calendar = .current) async -> Self {
        guard HKHealthStore.isHealthDataAvailable() else { return Self() }
        let store = HKHealthStore()
        let start = calendar.startOfDay(for: now)
        async let count = total(store, .stepCount, .count(), from: start, to: now)
        async let energy = total(store, .activeEnergyBurned, .kilocalorie(), from: start, to: now)
        async let minutes = sleep(store, window: sleepWindow(now: now, calendar: calendar))
        return await Self(steps: count.map { Int($0.rounded()) }, sleepMinutes: minutes,
                          activeCalories: energy.map { Int($0.rounded()) })
    }

    static func total(
        _ store: HKHealthStore, _ type: HKQuantityTypeIdentifier, _ unit: HKUnit, from start: Date, to end: Date
    ) async -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let query = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(type), predicate: predicate),
            options: .cumulativeSum
        )
        guard let result = try? await query.result(for: store),
              let value = result.sumQuantity()?.doubleValue(for: unit) else { return nil }
        return value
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
        ViewThatFits(in: .horizontal) {
            if !size.isAccessibilitySize {
                HStack(spacing: 0) {
                    readings
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 16) {
                readings
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private var readings: some View {
        tile("Steps", icon: "figure.walk", value: health.steps?.formatted())
        tile("Last night", icon: "bed.double.fill", value: health.sleepMinutes.map { "\($0 / 60)h \($0 % 60)m" })
        if let calories = health.activeCalories {
            tile("Active", icon: "flame.fill", value: "\(calories.formatted()) kcal")
        }
    }

    private func tile(_ title: String, icon: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(title)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(FitnessPalette.accent)
            Text(value ?? "No data")
                .font(.headline.monospacedDigit())
                .foregroundStyle(value == nil ? FitnessPalette.muted : FitnessPalette.ink)
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}

struct TodayNutrition: Equatable, Sendable {
    var calories: Double?
    var protein: Double?
    var carbs: Double?
    var fat: Double?

    var hasData: Bool { [calories, protein, carbs, fat].contains { $0 != nil } }

    static func read(now: Date = .now, calendar: Calendar = .current) async -> Self {
        guard HKHealthStore.isHealthDataAvailable() else { return Self() }
        let store = HKHealthStore()
        let start = calendar.startOfDay(for: now)
        async let calories = TodayHealth.total(store, .dietaryEnergyConsumed, .kilocalorie(), from: start, to: now)
        async let protein = TodayHealth.total(store, .dietaryProtein, .gram(), from: start, to: now)
        async let carbs = TodayHealth.total(store, .dietaryCarbohydrates, .gram(), from: start, to: now)
        async let fat = TodayHealth.total(store, .dietaryFatTotal, .gram(), from: start, to: now)
        return await Self(calories: calories, protein: protein, carbs: carbs, fat: fat)
    }
}

struct NutritionCard: View {
    let nutrition: TodayNutrition

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    title
                    Spacer(minLength: 12)
                    energy
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading) { title; energy }
            }
            if nutrition.hasData {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { macros }
                    VStack(alignment: .leading, spacing: 12) { macros }
                }
            } else {
                Text("No food logged in Apple Health today, or read access is off.")
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
        }
        .foregroundStyle(FitnessPalette.ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private var title: some View {
        Label("Nutrition", systemImage: "fork.knife")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(FitnessPalette.accent)
            .fixedSize()
    }

    @ViewBuilder
    private var energy: some View {
        if nutrition.hasData {
            Text(nutrition.calories.map { "\(Int($0.rounded()).formatted()) kcal" } ?? "— kcal")
                .font(.headline.monospacedDigit())
                .fixedSize()
                .accessibilityLabel("Calories consumed")
                .accessibilityValue(nutrition.calories.map { Int($0.rounded()).formatted() } ?? "No data")
        }
    }

    @ViewBuilder
    private var macros: some View {
        macro("Protein", nutrition.protein)
        macro("Carbs", nutrition.carbs)
        macro("Fat", nutrition.fat)
    }

    private func macro(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).foregroundStyle(FitnessPalette.muted)
            Text(value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) g" } ?? "—")
                .font(.headline.monospacedDigit())
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
