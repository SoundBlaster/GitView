import UIKit
import XCTest
@testable import InteractiveGrid

final class InteractiveGridTransitionTests: XCTestCase {
    func testOnePinchTraversesSuccessiveDensitiesAndReturnsAlongTheSamePath() throws {
        let stops = [GridDensityTimeline.Stop(columns: 8, cellWidth: 45), .init(columns: 6, cellWidth: 61),
                     .init(columns: 4, cellWidth: 94), .init(columns: 2, cellWidth: 192)]
        let timeline = try XCTUnwrap(GridDensityTimeline(stops: stops, initialColumns: 8))
        let atSixColumns = try XCTUnwrap(timeline.position(at: 61.0 / 45))
        XCTAssertEqual(atSixColumns.nearest.columns, 6)
        let extending = try XCTUnwrap(timeline.position(at: 75.0 / 45))
        XCTAssertEqual(extending.lower.columns, 6)
        XCTAssertEqual(extending.upper.columns, 4)
        XCTAssertEqual(extending.progress, 14.0 / 33, accuracy: 0.001)
        let longPinch = try XCTUnwrap(timeline.position(at: 150.0 / 45))
        XCTAssertEqual(longPinch.lower.columns, 4)
        XCTAssertEqual(longPinch.nearest.columns, 2)
        let reversing = try XCTUnwrap(timeline.position(at: 75.0 / 45))
        XCTAssertEqual(reversing.nearest.columns, extending.nearest.columns)
        XCTAssertEqual(reversing.progress, extending.progress, accuracy: 0.001)
        XCTAssertEqual(timeline.position(at: 1)?.nearest.columns, 8)
    }

    func testZoomOutKeepsMovingBeyondTheFirstSmallerDensity() throws {
        let stops = [GridDensityTimeline.Stop(columns: 8, cellWidth: 45), .init(columns: 6, cellWidth: 61),
                     .init(columns: 4, cellWidth: 94)]
        let timeline = try XCTUnwrap(GridDensityTimeline(stops: stops, initialColumns: 4))
        XCTAssertEqual(timeline.position(at: 0.68)?.nearest.columns, 6)
        XCTAssertEqual(timeline.position(at: 0.48)?.nearest.columns, 8)
        XCTAssertNil(timeline.position(at: .infinity))
    }

    func testTheSamePointInsideTheFocalCellFollowsTheMovingFingerCentroid() {
        let original = CGRect(x: 170, y: 218, width: 50, height: 50)
        let gestureStart = CGPoint(x: 180, y: 253)
        let focalPoint = GridPinchFocalPoint(frame: original, gesturePoint: gestureStart)
        let resizedInAnotherColumn = CGRect(x: 242, y: 194, width: 96, height: 96)
        let movingCentroid = CGPoint(x: 192, y: 274)
        let translation = focalPoint.translation(frame: resizedInAnotherColumn, gesturePoint: movingCentroid)
        let resized = resizedInAnotherColumn.offsetBy(dx: translation.width, dy: translation.height)
        XCTAssertEqual(resized.minX + resized.width * 0.2, movingCentroid.x, accuracy: 0.001)
        XCTAssertEqual(resized.minY + resized.height * 0.7, movingCentroid.y, accuracy: 0.001)
        XCTAssertEqual(focalPoint.translation(frame: original, gesturePoint: gestureStart), .zero)
    }

    func testSlotReplacementNeverDisplaysTwoSetsOfLabels() {
        for progress in stride(from: CGFloat(0), through: 1, by: 0.05) {
            let outgoing = GridSlotContentFade.foregroundMultiplier(layerOpacity: 1 - progress)
            let incoming = GridSlotContentFade.foregroundMultiplier(layerOpacity: progress)
            XCTAssertTrue(outgoing == 0 || incoming == 0)
        }
        XCTAssertEqual(GridSlotContentFade.foregroundMultiplier(layerOpacity: 1), 1)
        XCTAssertEqual(GridSlotContentFade.foregroundMultiplier(layerOpacity: 0.5), 0)
    }

    func testReflowKeepsTheAnchorItemWhileOtherSlotsChangeContent() throws {
        let source = GridSlotGeometry(columns: 8, count: 100, size: 45, spacing: 4, left: 16, top: 0)
        let destination = GridSlotGeometry(columns: 6, count: 100, size: 61, spacing: 4, left: 16, top: -234)
        let anchor = 53
        let transition = GridSlotTransition(source: source, destination: destination, anchor: anchor, viewportHeight: 600)
        let focus = try XCTUnwrap(transition.contents.first { $0.id == GridSlot(column: 0, row: 0) })
        let neighbor = try XCTUnwrap(transition.contents.first { $0.id == GridSlot(column: -1, row: -1) })
        XCTAssertEqual(focus.source, anchor)
        XCTAssertEqual(focus.destination, anchor)
        XCTAssertEqual(focus.frame(progress: 0.5).width, 53, accuracy: 0.01)
        XCTAssertEqual(focus.frame(progress: 0.5).midY, focus.start.midY, accuracy: 1)
        XCTAssertNotEqual(neighbor.source, neighbor.destination)
        for fraction in [0.25, 0.5, 0.75] as [CGFloat] {
            XCTAssertEqual(focus.frame(progress: fraction).minX - neighbor.frame(progress: fraction).maxX, 4, accuracy: 0.01)
            XCTAssertEqual(focus.frame(progress: fraction).minY - neighbor.frame(progress: fraction).maxY, 4, accuracy: 0.01)
        }
    }

    func testPartialLastRowAndSingleColumnRetainDistinctSlots() throws {
        let source = GridSlotGeometry(columns: 2, count: 5, size: 165, spacing: 4, left: 16, top: 0)
        let destination = GridSlotGeometry(columns: 1, count: 5, size: 320, spacing: 4, left: 16, top: -400)
        let transition = GridSlotTransition(source: source, destination: destination, anchor: 4, viewportHeight: 1000)
        XCTAssertEqual(Set(transition.contents.compactMap(\.source)), Set(0..<5))
        let focus = try XCTUnwrap(transition.contents.first { $0.id == GridSlot(column: 0, row: 0) })
        XCTAssertEqual(focus.destination, 4)
        for fraction in [0.25, 0.5, 0.75] as [CGFloat] {
            let frames = transition.contents.map { $0.frame(progress: fraction) }
            for (index, frame) in frames.enumerated() {
                XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) })
            }
        }
    }
}
