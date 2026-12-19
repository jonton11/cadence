import SwiftUI
import UIKit
import XCTest
@testable import FitnessApp

final class TodayWeightDirectionTests: XCTestCase {
    func testHigherLowerAndEqualAfterDisplayRounding() throws {
        let calendar = try vancouver()
        let now = try date(calendar, 2026, 6, 15, 9)
        let today = try date(calendar, 2026, 6, 15, 8)
        let yesterday = try date(calendar, 2026, 6, 14, 21)

        let higher = try XCTUnwrap(TodayHealth.weight(from: [
            sample(81.2, today), sample(80.4, yesterday),
        ], now: now, calendar: calendar))
        XCTAssertEqual(higher.kilograms, 81.2)
        XCTAssertEqual(higher.direction(in: .kilograms), .up)
        XCTAssertEqual(higher.direction(in: .kilograms)?.symbolName, "arrow.up.right")

        let lower = try XCTUnwrap(TodayHealth.weight(from: [
            sample(79.2, today), sample(80.4, yesterday),
        ], now: now, calendar: calendar))
        XCTAssertEqual(lower.direction(in: .kilograms), .down)
        XCTAssertEqual(lower.direction(in: .kilograms)?.symbolName, "arrow.down.right")

        XCTAssertEqual(TodayHealth.WeightUnit.kilograms.amount(72.34), TodayHealth.WeightUnit.kilograms.amount(72.26))
        XCTAssertNotEqual(72.34, 72.26)
        let visuallySame = try XCTUnwrap(TodayHealth.weight(from: [
            sample(72.34, today), sample(72.26, yesterday),
        ], now: now, calendar: calendar))
        XCTAssertNil(visuallySame.direction(in: .kilograms))
        XCTAssertEqual(visuallySame.direction(in: .pounds), .up)
        XCTAssertTrue(visuallySame.rowAccessibilityLabel(in: .pounds).hasSuffix("lb, up from yesterday"))
    }

    func testWeightToggleUsesOriginalReadingAndDisplayedPrecision() {
        let kg = TodayHealth.WeightUnit.kilograms
        let lb = kg.alternate
        let weight = TodayHealth.Weight(kilograms: 74.3, date: .now, yesterdayKilograms: 74.5)
        XCTAssertEqual(lb, .pounds)
        XCTAssertEqual(weight.value(in: lb), 163.8.formatted(.number) + " lb")
        XCTAssertEqual(weight.value(in: lb.alternate), 74.3.formatted(.number) + " kg")
        XCTAssertEqual(weight.direction(in: lb), .down)
        XCTAssertTrue(weight.rowAccessibilityLabel(in: lb).contains(weight.value(in: lb)))
        let close = TodayHealth.Weight(kilograms: 72.351, date: .now, yesterdayKilograms: 72.349)
        XCTAssertEqual(close.direction(in: kg), .up)
        XCTAssertNil(close.direction(in: lb))
        XCTAssertFalse(close.rowAccessibilityLabel(in: lb).contains("yesterday"))
        let stale = TodayHealth.Weight(kilograms: 72, date: .now, yesterdayKilograms: nil)
        XCTAssertNil(stale.direction(in: lb))
    }

    func testMultipleSamplesCompareLatestTodayWithLatestYesterday() throws {
        let calendar = try vancouver()
        let now = try date(calendar, 2026, 6, 15, 18)
        let weight = try XCTUnwrap(TodayHealth.weight(from: [
            sample(83.4, try date(calendar, 2026, 6, 15, 16)),
            sample(81.0, try date(calendar, 2026, 6, 15, 7)),
            sample(80.0, try date(calendar, 2026, 6, 14, 20)),
            sample(77.5, try date(calendar, 2026, 6, 14, 6)),
        ], now: now, calendar: calendar))
        XCTAssertEqual(weight.kilograms, 83.4)
        XCTAssertEqual(weight.date, try date(calendar, 2026, 6, 15, 16))
        XCTAssertEqual(weight.direction(in: .kilograms), .up)

        let lower = try XCTUnwrap(TodayHealth.weight(from: [
            sample(78.2, try date(calendar, 2026, 6, 15, 16)),
            sample(79.0, try date(calendar, 2026, 6, 15, 7)),
            sample(80.5, try date(calendar, 2026, 6, 14, 20)),
        ], now: now, calendar: calendar))
        XCTAssertEqual(lower.kilograms, 78.2)
        XCTAssertEqual(lower.direction(in: .kilograms), .down)
    }

    func testMissingYesterdayTodayOrOlderReadingOmitsTheArrow() throws {
        let calendar = try vancouver()
        let now = try date(calendar, 2026, 6, 15, 9)
        let today = try date(calendar, 2026, 6, 15, 8)
        let yesterday = try date(calendar, 2026, 6, 14, 8)
        let twoDaysAgo = try date(calendar, 2026, 6, 13, 8)

        let missingYesterday = try XCTUnwrap(TodayHealth.weight(from: [
            sample(81, today), sample(70, twoDaysAgo),
        ], now: now, calendar: calendar))
        XCTAssertEqual(missingYesterday.kilograms, 81)
        XCTAssertEqual(missingYesterday.date, today)
        XCTAssertNil(missingYesterday.direction(in: .kilograms))

        let missingToday = try XCTUnwrap(TodayHealth.weight(from: [
            sample(80.2, yesterday), sample(79, twoDaysAgo),
        ], now: now, calendar: calendar))
        XCTAssertEqual(missingToday.kilograms, 80.2)
        XCTAssertEqual(missingToday.date, yesterday)
        XCTAssertNil(missingToday.direction(in: .kilograms))

        let stale = try XCTUnwrap(TodayHealth.weight(from: [
            sample(78.5, twoDaysAgo),
        ], now: now, calendar: calendar))
        XCTAssertEqual(stale.kilograms, 78.5)
        XCTAssertEqual(stale.date, twoDaysAgo)
        XCTAssertNil(stale.direction(in: .kilograms))

        XCTAssertNil(TodayHealth.weight(from: [], now: now, calendar: calendar))
    }

    func testFutureSamplesAndExactMidnightStayOnTheLocalDay() throws {
        let calendar = try vancouver()
        let now = try date(calendar, 2026, 6, 15, 9)
        let startToday = calendar.startOfDay(for: now)
        let startYesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: startToday))
        let bounds = try XCTUnwrap(TodayHealth.dayBounds(now: now, calendar: calendar))
        XCTAssertEqual(bounds.yesterdayEnd, startToday)
        XCTAssertEqual(bounds.yesterdayStart, startYesterday)
        XCTAssertLessThan(now, bounds.todayEnd)
        XCTAssertEqual(bounds.todayEnd.timeIntervalSinceReferenceDate.nextDown, now.timeIntervalSinceReferenceDate)

        let weight = try XCTUnwrap(TodayHealth.weight(from: [
            sample(99, now.addingTimeInterval(60)),
            sample(81.2, now),
            sample(83, try date(calendar, 2026, 6, 15, 7)),
            sample(79, startToday.addingTimeInterval(-1)),
            sample(70, startYesterday.addingTimeInterval(-1)),
        ], now: now, calendar: calendar))
        XCTAssertEqual(weight.kilograms, 81.2)
        XCTAssertEqual(weight.date, now)
        XCTAssertEqual(weight.direction(in: .kilograms), .up)

        let midnight = try XCTUnwrap(TodayHealth.weight(from: [
            sample(81.2, startToday),
            sample(70, startYesterday.addingTimeInterval(-1)),
        ], now: now, calendar: calendar))
        XCTAssertEqual(midnight.kilograms, 81.2)
        XCTAssertEqual(midnight.date, startToday)
        XCTAssertNil(midnight.direction(in: .kilograms))

        let onlyFuture = TodayHealth.weight(from: [
            sample(99, now.addingTimeInterval(1)),
        ], now: now, calendar: calendar)
        XCTAssertNil(onlyFuture)
    }

    func testDaylightSavingUsesLocalCalendarDays() throws {
        let match = try XCTUnwrap(daylightSavingCalendar(), "No 23-hour and 25-hour local days were available")
        let calendar = match.calendar
        let short = match.short
        let long = match.long
        XCTAssertEqual(short.end.timeIntervalSince(short.start), 23 * 3600, accuracy: 1)
        XCTAssertEqual(long.end.timeIntervalSince(long.start), 25 * 3600, accuracy: 1)

        let morningAfterShort = short.end.addingTimeInterval(10 * 3600)
        let spring = try XCTUnwrap(TodayHealth.weight(from: [
            sample(82, short.end.addingTimeInterval(8 * 3600)),
            sample(81, short.start.addingTimeInterval(4 * 3600)),
            sample(70, short.start.addingTimeInterval(1.5 * 3600)),
            sample(60, short.start.addingTimeInterval(-3600)),
        ], now: morningAfterShort, calendar: calendar))
        XCTAssertEqual(spring.kilograms, 82)
        XCTAssertEqual(spring.direction(in: .kilograms), .up)

        let duringShort = short.start.addingTimeInterval(10 * 3600)
        let sameShortDay = try XCTUnwrap(TodayHealth.weight(from: [
            sample(83, short.start.addingTimeInterval(8 * 3600)),
            sample(70, short.start.addingTimeInterval(1.5 * 3600)),
            sample(80, short.start.addingTimeInterval(-5 * 3600)),
        ], now: duringShort, calendar: calendar))
        XCTAssertEqual(sameShortDay.kilograms, 83)
        XCTAssertEqual(sameShortDay.direction(in: .kilograms), .up)

        let morningAfterLong = long.end.addingTimeInterval(10 * 3600)
        let fall = try XCTUnwrap(TodayHealth.weight(from: [
            sample(82, long.end.addingTimeInterval(8 * 3600)),
            sample(81, long.start.addingTimeInterval(2.5 * 3600)),
            sample(70, long.start.addingTimeInterval(1.5 * 3600)),
        ], now: morningAfterLong, calendar: calendar))
        XCTAssertEqual(fall.kilograms, 82)
        XCTAssertEqual(fall.direction(in: .kilograms), .up)

        let midnight = try XCTUnwrap(TodayHealth.weight(from: [
            sample(83, long.end),
            sample(81, long.start.addingTimeInterval(2.5 * 3600)),
        ], now: morningAfterLong, calendar: calendar))
        XCTAssertEqual(midnight.date, long.end)
        XCTAssertEqual(midnight.direction(in: .kilograms), .up)
    }

    func testTimeZoneChangesWhichLocalDayIsCompared() throws {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let vancouver = try vancouver()
        let now = try date(tokyo, 2026, 12, 16, 10)
        XCTAssertEqual(tokyo.component(.day, from: now), 16)
        XCTAssertEqual(vancouver.component(.day, from: now), 15)

        let samples = [
            sample(82, try date(tokyo, 2026, 12, 16, 8)),
            sample(80, try date(tokyo, 2026, 12, 15, 21)),
        ]
        let inTokyo = try XCTUnwrap(TodayHealth.weight(from: samples, now: now, calendar: tokyo))
        XCTAssertEqual(inTokyo.kilograms, 82)
        XCTAssertEqual(inTokyo.direction(in: .kilograms), .up)

        let inVancouver = try XCTUnwrap(TodayHealth.weight(from: samples, now: now, calendar: vancouver))
        XCTAssertEqual(inVancouver.kilograms, 82)
        XCTAssertNil(inVancouver.direction(in: .kilograms))
    }

    func testUnreadableOrDisabledHealthShowsNoArrow() async throws {
        let calendar = try vancouver()
        let now = try date(calendar, 2026, 6, 15, 9)
        let samples = [
            sample(82, try date(calendar, 2026, 6, 15, 8)),
            sample(80, try date(calendar, 2026, 6, 14, 8)),
        ]
        let yesterdayFailed = try XCTUnwrap(TodayHealth.weight(
            from: samples, now: now, calendar: calendar, yesterdayUnreadable: true
        ))
        XCTAssertEqual(yesterdayFailed.kilograms, 82)
        XCTAssertNil(yesterdayFailed.direction(in: .kilograms))

        XCTAssertNil(TodayHealth.weight(
            from: samples, now: now, calendar: calendar, latestUnreadable: true
        ))

        let disabled = await TodayHealth.read(now: now, calendar: calendar, healthDataAvailable: false)
        XCTAssertNil(disabled.steps)
        XCTAssertNil(disabled.sleepMinutes)
        XCTAssertNil(disabled.activeCalories)
        XCTAssertNil(disabled.weight)
    }

    func testWeightDateAppearsOnlyAfterTheLocalDayChanges() throws {
        let calendar = try vancouver()
        let evening = try date(calendar, 2026, 6, 15, 23, 59)
        let morning = try date(calendar, 2026, 6, 15, 8)
        let midnight = try date(calendar, 2026, 6, 16, 0)
        let weight = TodayHealth.Weight(kilograms: 75, date: evening, yesterdayKilograms: nil)
        XCTAssertEqual(weight.rowTitle(on: morning, calendar: calendar), "Weight")
        XCTAssertEqual(weight.rowTitle(on: midnight, calendar: calendar), "Weight · \(weight.measurementDateText)")
        let nextDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: evening))
        XCTAssertTrue(weight.rowAccessibilityLabel(in: .pounds, on: nextDay).contains(weight.measurementDateText))
    }

    func testVoiceOverAnnouncesDirectionOnlyWhenTheArrowIsShown() throws {
        let calendar = try vancouver()
        let day = try date(calendar, 2026, 6, 15, 8)
        let up = TodayHealth.Weight(kilograms: 81.44, date: day, yesterdayKilograms: 80)
        XCTAssertTrue(up.rowAccessibilityLabel(in: .kilograms).hasSuffix("\(TodayHealth.WeightUnit.kilograms.amount(81.44)) kg, up from yesterday"))
        XCTAssertEqual(up.rowAccessibilityLabel(in: .kilograms).components(separatedBy: "up from yesterday").count, 2)
        XCTAssertFalse(up.rowAccessibilityLabel(in: .kilograms).localizedCaseInsensitiveContains("arrow"))
        XCTAssertFalse(up.rowAccessibilityLabel(in: .kilograms, on: day).contains(up.measurementDateText))

        let down = TodayHealth.Weight(kilograms: 79.1, date: day, yesterdayKilograms: 81)
        XCTAssertTrue(down.rowAccessibilityLabel(in: .kilograms).hasSuffix("down from yesterday"))
        XCTAssertFalse(down.rowAccessibilityLabel(in: .kilograms).localizedCaseInsensitiveContains("arrow"))

        let unchanged = TodayHealth.Weight(kilograms: 80, date: day, yesterdayKilograms: nil)
        XCTAssertFalse(unchanged.rowAccessibilityLabel(in: .kilograms).localizedCaseInsensitiveContains("yesterday"))
        XCTAssertEqual(unchanged.value(in: .kilograms), "\(TodayHealth.WeightUnit.kilograms.amount(80)) kg")
    }

    @MainActor
    func testRendersWeightDirectionCards() throws {
        let calendar = try vancouver()
        let today = try date(calendar, 2026, 6, 15, 8)
        let staleDay = try date(calendar, 2026, 6, 13, 8)
        let cases: [(String, TodayHealth.Weight, CGFloat, DynamicTypeSize)] = [
            ("up", .init(kilograms: 81.4, date: today, yesterdayKilograms: 80), 390, .large),
            ("down", .init(kilograms: 79.6, date: today, yesterdayKilograms: 81), 390, .large),
            ("unchanged", .init(kilograms: 80.2, date: today, yesterdayKilograms: nil), 390, .large),
            ("stale", .init(kilograms: 80.8, date: staleDay, yesterdayKilograms: nil), 390, .large),
            ("up-narrow-large-text", .init(kilograms: 81.4, date: today, yesterdayKilograms: 80), 280, .accessibility2),
        ]
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for item in cases {
            let health = TodayHealth(steps: 8432, sleepMinutes: 7 * 60 + 24, activeCalories: 418, weight: item.1)
            let image = snapshot(card(health, day: today, width: item.2, typeSize: item.3), width: item.2).image
            let attachment = XCTAttachment(image: image)
            attachment.name = "today-weight-\(item.0)"
            attachment.lifetime = .keepAlways
            add(attachment)
            try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("today-weight-\(item.0).png"))
            XCTAssertGreaterThan(image.size.width, 100)
            XCTAssertGreaterThan(image.size.height, 80)
        }
    }

    private func vancouver() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Vancouver"))
        return calendar
    }

    private func date(
        _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0
    ) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func sample(_ kilograms: Double, _ end: Date) -> TodayHealth.BodyMassSample {
        TodayHealth.BodyMassSample(kilograms: kilograms, end: end)
    }

    private func card(_ health: TodayHealth, day: Date, width: CGFloat, typeSize: DynamicTypeSize) -> some View {
        TodayHealthTiles(health: health, day: day)
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.colorScheme, .light)
            .frame(width: width)
            .padding(16)
            .background(FitnessPalette.canvas)
    }

    @MainActor
    private func mount<Content: View>(_ root: Content, width: CGFloat) -> (host: UIHostingController<Content>, window: UIWindow) {
        let host = UIHostingController(rootView: root)
        host.overrideUserInterfaceStyle = .light
        let fitted = host.sizeThatFits(in: CGSize(width: width, height: 2000))
        let size = CGSize(width: width, height: max(ceil(fitted.height), 120))
        host.view.bounds = CGRect(origin: .zero, size: size)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = .light
        window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        return (host, window)
    }

    @MainActor
    private func snapshot<Content: View>(_ root: Content, width: CGFloat) -> (image: UIImage, window: UIWindow) {
        let mounted = mount(root, width: width)
        let size = mounted.window.bounds.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            mounted.window.drawHierarchy(in: mounted.window.bounds, afterScreenUpdates: true)
        }
        return (image, mounted.window)
    }

    private func daylightSavingCalendar() -> (calendar: Calendar, short: (start: Date, end: Date), long: (start: Date, end: Date))? {
        for identifier in ["America/Los_Angeles", "America/Vancouver"] {
            guard let timeZone = TimeZone(identifier: identifier) else { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            for year in [2026, 2025, 2024] {
                if let short = calendarDay(ofLength: 23 * 3600, year: year, calendar: calendar),
                   let long = calendarDay(ofLength: 25 * 3600, year: year, calendar: calendar) {
                    return (calendar, short, long)
                }
            }
        }
        return nil
    }

    private func calendarDay(
        ofLength seconds: TimeInterval, year: Int, calendar: Calendar
    ) -> (start: Date, end: Date)? {
        guard let january = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
        var cursor = calendar.startOfDay(for: january)
        for _ in 0..<370 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { return nil }
            if abs(next.timeIntervalSince(cursor) - seconds) < 1 { return (cursor, next) }
            if calendar.component(.year, from: next) > year { return nil }
            cursor = next
        }
        return nil
    }

}
