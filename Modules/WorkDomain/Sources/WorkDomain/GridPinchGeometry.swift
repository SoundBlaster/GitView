import Foundation

public enum GridPinchGeometry {
    /// Keeps the same item's center at the same viewport position where scrolling permits.
    public static func verticalOffset(itemCenter: Double, viewportCenter: Double, minimum: Double, maximum: Double) -> Double {
        guard itemCenter.isFinite, viewportCenter.isFinite, minimum.isFinite, maximum.isFinite, minimum <= maximum else { return 0 }
        return min(maximum, max(minimum, itemCenter - viewportCenter))
    }
}
