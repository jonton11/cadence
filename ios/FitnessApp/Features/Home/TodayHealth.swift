import HealthKit
import SwiftUI

struct TodayHealth: Equatable, Sendable {
    var steps: Int?
    var sleepMinutes: Int?
    var activeCalories: Int?

    enum WeightUnit: String, Sendable {
        case kilograms = "kg"
        case pounds = "lb"

        var alternate: Self { self == .kilograms ? .pounds : .kilograms }

        func amount(_ kilograms: Double) -> String {
            let mass = Measurement(value: kilograms, unit: UnitMass.kilograms)
            let value = self == .pounds ? mass.converted(to: .pounds).value : kilograms
            return value.formatted(.number.precision(.fractionLength(1)))
        }
    }

    struct Weight: Equatable, Sendable {
        let kilograms: Double
        let date: Date
        let yesterdayKilograms: Double?

        func direction(in unit: WeightUnit) -> Direction? {
            guard let yesterdayKilograms, unit.amount(kilograms) != unit.amount(yesterdayKilograms) else { return nil }
            return kilograms > yesterdayKilograms ? .up : .down
        }

        enum Direction: Equatable, Sendable {
            case up, down

            var symbolName: String {
                switch self {
                case .up: "arrow.up.right"
                case .down: "arrow.down.right"
                }
            }

            var voiceOverPhrase: String {
                switch self {
                case .up: "up from yesterday"
                case .down: "down from yesterday"
                }
            }
        }

        var measurementDateText: String {
            date.formatted(.dateTime.month(.abbreviated).day().year())
        }

        func value(in unit: WeightUnit) -> String {
            "\(unit.amount(kilograms)) \(unit.rawValue)"
        }

        func rowTitle(on day: Date, calendar: Calendar = .current) -> String {
            calendar.isDate(date, inSameDayAs: day) ? "Weight" : "Weight · \(measurementDateText)"
        }

        func rowAccessibilityLabel(in unit: WeightUnit, on day: Date = .now) -> String {
            let label = "\(rowTitle(on: day)), \(value(in: unit))"
            guard let direction = direction(in: unit) else { return label }
            return "\(label), \(direction.voiceOverPhrase)"
        }
    }

    struct BodyMassSample: Equatable, Sendable {
        var kilograms: Double
        var end: Date
    }

    struct DayBounds: Equatable, Sendable {
        var todayStart: Date
        /// Exclusive HealthKit end just after `now`, so a sample at this instant counts.
        var todayEnd: Date
        var yesterdayStart: Date
        /// Local midnight starting today. Yesterday's sample must end before this.
        var yesterdayEnd: Date
    }

    var weight: Weight?

    /// HealthKit's strict end is exclusive. The next representable instant includes
    /// a reading at `now` and excludes every later one.
    static func queryEnd(including now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.nextUp)
    }

    static func dayBounds(now: Date, calendar: Calendar) -> DayBounds? {
        let todayStart = calendar.startOfDay(for: now)
        guard let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) else { return nil }
        return DayBounds(
            todayStart: todayStart,
            todayEnd: queryEnd(including: now),
            yesterdayStart: yesterdayStart,
            yesterdayEnd: todayStart
        )
    }

    static func weight(
        from samples: [BodyMassSample],
        now: Date,
        calendar: Calendar,
        latestUnreadable: Bool = false,
        yesterdayUnreadable: Bool = false
    ) -> Weight? {
        if latestUnreadable { return nil }
        let visible = samples.filter { $0.end <= now }
        guard let latest = visible.max(by: { $0.end < $1.end }) else { return nil }
        var yesterday: BodyMassSample?
        if !yesterdayUnreadable, let bounds = dayBounds(now: now, calendar: calendar), latest.end >= bounds.todayStart {
            yesterday = visible
                .filter { $0.end >= bounds.yesterdayStart && $0.end < bounds.yesterdayEnd }
                .max(by: { $0.end < $1.end })
        }
        return Weight(kilograms: latest.kilograms, date: latest.end, yesterdayKilograms: yesterday?.kilograms)
    }

    private struct FetchedSample {
        var sample: BodyMassSample?
        var unreadable = false
    }

    private static func lastWeight(_ store: HKHealthStore, now: Date, calendar: Calendar) async -> Weight? {
        let bounds = dayBounds(now: now, calendar: calendar)
        let latest = await fetch(store, from: nil, until: bounds?.todayEnd ?? queryEnd(including: now))
        guard !latest.unreadable, let sample = latest.sample, sample.end <= now else { return nil }
        var samples = [sample]
        var yesterdayUnreadable = false
        if let bounds, sample.end >= bounds.todayStart {
            let yesterday = await fetch(store, from: bounds.yesterdayStart, until: bounds.yesterdayEnd)
            yesterdayUnreadable = yesterday.unreadable
            if let previous = yesterday.sample {
                samples.append(previous)
            }
        }
        return weight(
            from: samples, now: now, calendar: calendar, yesterdayUnreadable: yesterdayUnreadable
        )
    }

    private static func fetch(_ store: HKHealthStore, from start: Date?, until end: Date) async -> FetchedSample {
        let options: HKQueryOptions = start == nil ? .strictEndDate : [.strictStartDate, .strictEndDate]
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: options)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.endDate, order: .reverse)], limit: 1
        )
        do {
            guard let sample = try await query.result(for: store).first else { return FetchedSample() }
            return FetchedSample(sample: BodyMassSample(
                kilograms: sample.quantity.doubleValue(for: .gramUnit(with: .kilo)), end: sample.endDate
            ))
        } catch {
            return FetchedSample(unreadable: true)
        }
    }

    static func read(
        now: Date = .now,
        calendar: Calendar = .current,
        healthDataAvailable: Bool = HKHealthStore.isHealthDataAvailable()
    ) async -> Self {
        guard healthDataAvailable else { return Self() }
        let store = HKHealthStore()
        let start = calendar.startOfDay(for: now)
        async let weight = lastWeight(store, now: now, calendar: calendar)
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
    let day: Date
    @AppStorage("today.weightUnit") private var weightUnit: TodayHealth.WeightUnit = .kilograms

    var body: some View {
        ReadingsCard(title: "Health", icon: "heart.fill", bottomPadding: health.weight == nil ? 18 : 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { readings }
                VStack(alignment: .leading, spacing: 12) { readings }
            }
            if let weight = health.weight {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        weightUnit = weightUnit.alternate
                    } label: {
                        weightRow(weight)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(weight.rowAccessibilityLabel(in: weightUnit, on: day))
                    .accessibilityHint(weightUnit == .kilograms ? "Show in pounds" : "Show in kilograms")
                }
            }
        }
    }

    private func weightRow(_ weight: TodayHealth.Weight) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                weightLabel(weight)
                Spacer(minLength: 12)
                weightValue(weight)
            }
            VStack(alignment: .leading, spacing: 4) {
                weightLabel(weight)
                weightValue(weight)
            }
        }
        .font(.subheadline)
    }

    private func weightLabel(_ weight: TodayHealth.Weight) -> some View {
        Text(weight.rowTitle(on: day))
            .foregroundStyle(FitnessPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func weightValue(_ weight: TodayHealth.Weight) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(weight.value(in: weightUnit))
                .fontWeight(.semibold)
                .monospacedDigit()
            if let direction = weight.direction(in: weightUnit) {
                Image(systemName: direction.symbolName)
                    .font(.caption)
                    .foregroundStyle(FitnessPalette.muted)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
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
        reading("Carbs", grams(nutrition.carbs))
        reading("Fat", grams(nutrition.fat))
        reading("Protein", grams(nutrition.protein))
    }

    private func grams(_ value: Double?) -> String? {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) g" }
    }
}

private struct ReadingsCard<Content: View>: View {
    let title: String
    let icon: String
    var summary: Text? = nil
    var bottomPadding: CGFloat = 18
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
        .padding([.horizontal, .top], 18)
        .padding(.bottom, bottomPadding)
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
