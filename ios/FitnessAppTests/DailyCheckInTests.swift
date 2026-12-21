import XCTest
@testable import FitnessApp

final class DailyCheckInTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Vancouver")!
        return calendar
    }

    func testOneLocalTimePerDayAcrossBothClockChanges() throws {
        for month in [3, 11] {
            let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: 1, hour: 1)))
            let requests = CheckInPlan.requests(now: now, calendar: calendar, minute: 20 * 60 + 15,
                                                logged: [], workingOut: false, alreadySent: nil)
            XCTAssertEqual(requests.count, CheckInPlan.horizon)
            for (id, components) in requests {
                let date = try XCTUnwrap(calendar.date(from: components))
                XCTAssertEqual(id, CheckInPlan.identifier(date, calendar: calendar))
                XCTAssertEqual(components.hour, 20)
                XCTAssertEqual(components.minute, 15)
                XCTAssertNil(components.timeZone)
            }
        }
    }

    func testLoggingCancelsOnlyThatDayAndChangingTimeDoesNotSendTwice() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 8, hour: 16)))
        let today = CheckInPlan.identifier(now, calendar: calendar)
        let tomorrow = CheckInPlan.identifier(now.addingTimeInterval(86400), calendar: calendar)
        func plan(logged: [Date] = [], training: Bool = false, sent: String? = nil, hour: Int = 20) -> [String: DateComponents] {
            CheckInPlan.requests(now: now, calendar: calendar, minute: hour * 60,
                                 logged: logged, workingOut: training, alreadySent: sent)
        }
        XCTAssertNotNil(plan()[today])
        XCTAssertNil(plan(logged: [now, now])[today])
        XCTAssertNotNil(plan(logged: [now])[tomorrow])
        XCTAssertNil(plan(training: true)[today])
        XCTAssertNotNil(plan(training: true)[tomorrow])
        XCTAssertNil(plan(sent: today, hour: 21)[today])
        XCTAssertNil(plan(hour: 15)[today])
        XCTAssertNotNil(plan(logged: [now.addingTimeInterval(-86400)])[today])
    }

    func testLateResponseUsesOriginalCalendarDay() throws {
        let trigger = DateComponents(year: 2026, month: 8, day: 8, hour: 20)
        let scheduled = try XCTUnwrap(calendar.date(from: trigger))
        let late = scheduled.addingTimeInterval(5 * 3600)
        XCTAssertEqual(CheckInPlan.entryDate(trigger, calendar: calendar, now: late), scheduled)
        let sameDay = scheduled.addingTimeInterval(60)
        XCTAssertEqual(CheckInPlan.entryDate(trigger, calendar: calendar, now: sameDay), sameDay)
        XCTAssertNil(CheckInPlan.entryDate(trigger, calendar: calendar, now: scheduled.addingTimeInterval(-86400)))
    }

    @MainActor
    func testMovementSurvivesRelaunchAndRetryWithoutLosingDetails() async throws {
        let db = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let original = ActivityJournal(database: db, scope: "review") { _ in throw URLError(.notConnectedToInternet) }
        let draft = ActivityDraft(kind: .other, endedAt: .now.addingTimeInterval(1800),
                                  notes: "  Walk  ", focusTags: "Legs, Core, Legs")
        XCTAssertNil(original.record(draft))
        XCTAssertNotNil(original.record(draft))
        await original.sync()
        XCTAssertTrue(original.hasPending)
        let restored = ActivityJournal(database: db, scope: "review") { payload in
            XCTAssertEqual(payload.id, draft.id)
            XCTAssertEqual(payload.kind, .other)
            XCTAssertEqual(payload.startedAt, draft.startedAt.apiTimestamp)
            XCTAssertEqual(payload.endedAt, draft.endedAt?.apiTimestamp)
            XCTAssertEqual(payload.notes, "Walk")
            XCTAssertEqual(payload.focusTags, ["Legs", "Core"])
            return Activity(id: payload.id, kind: payload.kind, startedAt: payload.startedAt, endedAt: payload.endedAt,
                            notes: payload.notes, focusTags: payload.focusTags, source: .manual,
                            createdAt: payload.startedAt, updatedAt: payload.startedAt)
        }
        XCTAssertTrue(restored.hasPending)
        XCTAssertEqual(restored.entries.first?.kind, .other)
        await restored.sync()
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.entries.count, 1)
    }

    @MainActor
    func testLegacyRestDayStillBlocksDuplicates() throws {
        struct Legacy: Codable {
            let id: UUID
            let date: Date
            let pending: Bool
        }
        let db = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let legacy = Legacy(id: UUID(), date: .now, pending: true)
        try db.save(JSONEncoder().encode([legacy]), forKey: "rest_days:review")
        let journal = ActivityJournal(database: db, scope: "review") { _ in throw URLError(.notConnectedToInternet) }
        let entry = try XCTUnwrap(journal.entry(on: legacy.date))
        XCTAssertTrue(entry.pending)
        XCTAssertEqual(entry.payload.kind, .restDay)
        XCTAssertEqual(entry.payload.id, legacy.id)
        XCTAssertNotNil(journal.record(ActivityDraft(kind: .restDay, startedAt: legacy.date)))
    }

    @MainActor
    func testTemporaryServerOutageLeavesMovementPendingWithoutWarning() async throws {
        let db = try FitnessLocalDatabase(isStoredInMemoryOnly: true)
        let journal = ActivityJournal(database: db, scope: "review") { _ in
            throw ActivityAPIError.requestFailed(statusCode: 503)
        }
        XCTAssertNil(journal.record(ActivityDraft(kind: .basketball)))
        await journal.sync()
        XCTAssertTrue(journal.hasPending)
        XCTAssertFalse(journal.needsAttention)
    }
}
