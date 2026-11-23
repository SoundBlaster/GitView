import Testing
@testable import WorkDomain

struct GridPinchGeometryTests {
    @Test func anchorRemainsAtSameViewportCoordinateWhenPossible() {
        #expect(GridPinchGeometry.verticalOffset(itemCenter: 720, viewportCenter: 240, minimum: -20, maximum: 800) == 480)
        #expect(GridPinchGeometry.verticalOffset(itemCenter: 100, viewportCenter: 240, minimum: -20, maximum: 800) == -20)
        #expect(GridPinchGeometry.verticalOffset(itemCenter: 1_200, viewportCenter: 240, minimum: -20, maximum: 800) == 800)
    }
}
