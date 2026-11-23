import CoreGraphics

/// Maps the gesture's absolute scale to its current interval in the density ladder.
struct GridDensityTimeline {
    struct Stop {
        let columns: Int
        let cellWidth: CGFloat
    }

    struct Position {
        let lower: Stop
        let upper: Stop
        let progress: CGFloat

        var nearest: Stop { progress >= 0.5 ? upper : lower }
    }

    let stops: [Stop]
    let initialWidth: CGFloat

    init?(stops: [Stop], initialColumns: Int) {
        guard let start = stops.first(where: { $0.columns == initialColumns }), start.cellWidth > 0 else { return nil }
        self.stops = stops
        initialWidth = start.cellWidth
    }

    func position(at scale: CGFloat) -> Position? {
        guard scale.isFinite, scale > 0, stops.count > 1 else { return nil }
        let width = initialWidth * scale
        let upperIndex = stops.indices.dropFirst().first { width <= stops[$0].cellWidth } ?? (stops.count - 1)
        let lower = stops[upperIndex - 1]
        let upper = stops[upperIndex]
        let range = upper.cellWidth - lower.cellWidth
        guard range > 0 else { return nil }
        return Position(lower: lower, upper: upper, progress: min(1, max(0, (width - lower.cellWidth) / range)))
    }
}
