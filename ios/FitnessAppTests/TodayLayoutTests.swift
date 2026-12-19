import SwiftUI
import XCTest
@testable import FitnessApp

final class TodayLayoutTests: XCTestCase {
    func testDefaultOrderAndReset() throws {
        var layout = TodayLayout()
        XCTAssertEqual(cards(layout), [.health, .nutrition, .pinnedRoutine, .workout])
        layout.items.move(fromOffsets: [3], toOffset: 0)
        layout.items[2].isVisible = false
        let saved = try layout.encoded()
        XCTAssertEqual(cards(TodayLayout(data: saved)), [.workout, .health, .pinnedRoutine])

        layout = TodayLayout()
        XCTAssertEqual(TodayLayout(data: try layout.encoded()), TodayLayout())
        XCTAssertFalse(TodayLayout(data: saved).items[2].isVisible)
    }

    func testUnavailableSectionsReturnInTheirSavedPositions() throws {
        var layout = TodayLayout()
        layout.items.move(fromOffsets: [2], toOffset: 0)
        layout.items[1].isVisible = false
        XCTAssertEqual(cards(layout, health: false, pin: false), [.workout])
        XCTAssertEqual(cards(layout, nutrition: false), [.pinnedRoutine, .workout])
        XCTAssertEqual(cards(layout), [.pinnedRoutine, .nutrition, .workout])
    }

    func testHiddenWorkoutReturnsOnlyWhileActive() {
        var layout = TodayLayout()
        for index in layout.items.indices { layout.items[index].isVisible = false }
        XCTAssertTrue(cards(layout).isEmpty)
        XCTAssertEqual(cards(layout, active: true), [.workout])
        XCTAssertTrue(cards(layout).isEmpty)
    }

    func testMissingOrDuplicateSectionsAndInvalidData() throws {
        XCTAssertEqual(TodayLayout(data: Data("invalid".utf8)), TodayLayout())
        let item = TodayLayout.Item(id: .workout, isVisible: false)
        let data = try JSONEncoder().encode([item, item])
        let layout = TodayLayout(data: data)
        XCTAssertEqual(layout.items.map(\.id), [.workout, .health, .nutrition, .pinnedRoutine])
        XCTAssertFalse(layout.items[0].isVisible)
    }

    private func cards(
        _ layout: TodayLayout, health: Bool = true, nutrition: Bool = true,
        pin: Bool = true, active: Bool = false
    ) -> [TodayLayout.Card] {
        layout.visibleCards(healthEnabled: health, nutritionEnabled: nutrition, hasPin: pin, hasActiveWorkout: active)
    }
}
