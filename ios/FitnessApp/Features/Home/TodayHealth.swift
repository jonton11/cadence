import HealthKit
import SwiftUI

struct TodayHealth: Equatable, Sendable {
    var steps: Int?
    var sleepMinutes: Int?
    var activeCalories: Int?
    struct Weight: Equatable, Sendable {
        let kilograms: Double
        let date: Date
    }
    var weight: Weight?

    private static func lastWeight(_ store: HKHealthStore, now: Date) async -> Weight? {
        let predicate = HKQuery.predicateForSamples(withStart: nil, end: now, options: .strictEndDate)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.endDate, order: .reverse)], limit: 1
        )
        guard let sample = try? await query.result(for: store).first else { return nil }
        return Weight(kilograms: sample.quantity.doubleValue(for: .gramUnit(with: .kilo)), date: sample.endDate)
    }

    static func read(now: Date = .now, calendar: Calendar = .current) async -> Self {
        guard HKHealthStore.isHealthDataAvailable() else { return Self() }
        let store = HKHealthStore()
        let start = calendar.startOfDay(for: now)
        async let weight = lastWeight(store, now: now)
        async let count = total(store, .stepCount, .count(), from: start, to: now)
        async let energy = total(store, .activeEnergyBurned, .kilocalorie(), from: start, to: now)
        async let minutes = sleep(store, window: sleepWindow(now: now, calendar: calendar))
        return await Self(steps: count.map { Int($0.rounded()) }, sleepMinutes: minutes,
                          activeCalories: energy.map { Int($0.rounded()) }, weight: weight)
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

    var body: some View {
        ReadingsCard(title: "Health", icon: "heart.fill") {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { readings }
                VStack(alignment: .leading, spacing: 12) { readings }
            }
            if let weight = health.weight {
                Divider()
                LabeledContent {
                    Text("\(weight.kilograms.formatted(.number.precision(.fractionLength(1)))) kg")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                } label: {
                    Text("Weight · \(weight.date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .foregroundStyle(FitnessPalette.muted)
                }
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private var readings: some View {
        reading("Steps", health.steps?.formatted())
        reading("Last night", health.sleepMinutes.map { "\($0 / 60)h \($0 % 60)m" })
        if let calories = health.activeCalories {
            reading("Active kcal", calories.formatted())
        }
    }
}

struct TodayNutrition: Equatable, Sendable {
    var calories: Double?
    var protein: Double?
    var carbs: Double?
    var fat: Double?

    var hasData: Bool { [calories, protein, carbs, fat].contains { $0 != nil } }

    static func day(now: Date, calendar: Calendar) -> DateInterval? {
        calendar.dateInterval(of: .day, for: now)
    }

    static func read(now: Date = .now, calendar: Calendar = .current) async -> Self {
        guard HKHealthStore.isHealthDataAvailable() else { return Self() }
        let store = HKHealthStore()
        guard let day = day(now: now, calendar: calendar) else { return Self() }
        async let calories = TodayHealth.total(store, .dietaryEnergyConsumed, .kilocalorie(), from: day.start, to: day.end)
        async let protein = TodayHealth.total(store, .dietaryProtein, .gram(), from: day.start, to: day.end)
        async let carbs = TodayHealth.total(store, .dietaryCarbohydrates, .gram(), from: day.start, to: day.end)
        async let fat = TodayHealth.total(store, .dietaryFatTotal, .gram(), from: day.start, to: day.end)
        return await Self(calories: calories, protein: protein, carbs: carbs, fat: fat)
    }
}

struct NutritionCard: View {
    let nutrition: TodayNutrition

    var body: some View {
        ReadingsCard(title: "Nutrition", icon: "fork.knife", summary: calorieSummary) {
            if nutrition.hasData {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) { macros }
                    VStack(alignment: .leading, spacing: 12) { macros }
                }
            } else {
                Text("No food logged in Apple Health today, or read access is off.")
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
            }
        }
    }

    private var calorieSummary: Text? {
        guard nutrition.hasData else { return nil }
        let value = nutrition.calories.map { Int($0.rounded()).formatted() }
        return Text("\(value ?? "—") kcal")
            .accessibilityLabel("Calories consumed, \(value ?? "No data")")
    }

    @ViewBuilder
    private var macros: some View {
        reading("Protein", grams(nutrition.protein))
        reading("Carbs", grams(nutrition.carbs))
        reading("Fat", grams(nutrition.fat))
    }

    private func grams(_ value: Double?) -> String? {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) g" }
    }
}

private struct ReadingsCard<Content: View>: View {
    let title: String
    let icon: String
    var summary: Text? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        heading
                        Spacer(minLength: 12)
                        summary
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        heading
                        summary
                    }
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(FitnessPalette.muted)
            } else {
                heading
            }
            content()
        }
        .foregroundStyle(FitnessPalette.ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private var heading: some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(FitnessPalette.accent)
            .accessibilityAddTraits(.isHeader)
    }
}

private func reading(_ label: String, _ value: String?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(label).font(.subheadline).foregroundStyle(FitnessPalette.muted)
        Text(value ?? "—")
            .font(.title3.weight(.semibold).monospacedDigit())
            .foregroundStyle(value == nil ? FitnessPalette.muted : FitnessPalette.ink)
            .accessibilityLabel(value ?? "No data")
    }
    .fixedSize(horizontal: true, vertical: false)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
}
