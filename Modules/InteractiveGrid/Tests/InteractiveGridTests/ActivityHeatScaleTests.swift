import XCTest

@testable import InteractiveGrid

final class ActivityHeatScaleTests: XCTestCase {
    func testEmptyDayHasNoGreenTint() {
        XCTAssertNil(ActivityHeatScale.greenOpacity(for: 0))
    }

    func testBusyDaysRetainDistinctTint() throws {
        let activityCounts = [1, 5, 15, 30, 60, 100, 216]
        let opacities = try activityCounts.map { count in
            try XCTUnwrap(ActivityHeatScale.greenOpacity(for: count))
        }

        for (quieterDay, busierDay) in zip(opacities, opacities.dropFirst()) {
            XCTAssertGreaterThan(busierDay - quieterDay, 0.07)
        }
    }
}
