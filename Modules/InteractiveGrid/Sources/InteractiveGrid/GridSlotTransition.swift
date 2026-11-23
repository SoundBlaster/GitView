import CoreGraphics

/// Geometry of one density in the same viewport coordinate space as the pinch.
struct GridSlotGeometry {
    let columns: Int
    let count: Int
    let size: CGFloat
    let spacing: CGFloat
    let left: CGFloat
    let top: CGFloat

    var step: CGFloat { size + spacing }

    func item(column: Int, row: Int) -> Int? {
        guard row >= 0, (0..<columns).contains(column) else { return nil }
        let index = row * columns + column
        return index < count ? index : nil
    }

    func frame(column: Int, row: Int) -> CGRect {
        CGRect(x: left + CGFloat(column) * step, y: top + CGFloat(row) * step, width: size, height: size)
    }

    func visibleSlots(around anchor: Int, height: CGFloat) -> Set<GridSlot> {
        guard step > 0, count > 0 else { return [] }
        let first = max(0, Int(floor(-top / step)))
        let last = min((count - 1) / columns, Int(ceil((height - top) / step)))
        guard first <= last else { return [] }
        return Set((first...last).flatMap { row in
            (0..<columns).compactMap { column in
                guard item(column: column, row: row) != nil else { return nil }
                return GridSlot(column: column - anchor % columns, row: row - anchor / columns)
            }
        })
    }
}

struct GridSlot: Hashable {
    let column: Int
    let row: Int
}

/// Tracks the same point within a cell as the finger centroid moves and the cell changes size.
struct GridPinchFocalPoint {
    private let fraction: CGPoint
    private let gestureOffset: CGSize

    init(frame: CGRect, gesturePoint: CGPoint) {
        fraction = CGPoint(x: min(1, max(0, (gesturePoint.x - frame.minX) / frame.width)),
                           y: min(1, max(0, (gesturePoint.y - frame.minY) / frame.height)))
        gestureOffset = CGSize(width: frame.minX + frame.width * fraction.x - gesturePoint.x,
                               height: frame.minY + frame.height * fraction.y - gesturePoint.y)
    }

    func translation(frame: CGRect, gesturePoint: CGPoint) -> CGSize {
        CGSize(width: gesturePoint.x + gestureOffset.width - (frame.minX + frame.width * fraction.x),
               height: gesturePoint.y + gestureOffset.height - (frame.minY + frame.height * fraction.y))
    }
}

struct GridSlotTransition {
    struct Content: Identifiable {
        let id: GridSlot
        let source: Int?
        let destination: Int?
        let start: CGRect
        let end: CGRect

        func frame(progress: CGFloat) -> CGRect {
            CGRect(x: start.minX + (end.minX - start.minX) * progress,
                   y: start.minY + (end.minY - start.minY) * progress,
                   width: start.width + (end.width - start.width) * progress,
                   height: start.height + (end.height - start.height) * progress)
        }
    }

    let contents: [Content]
    let focalSlot: Content

    init(source: GridSlotGeometry, destination: GridSlotGeometry, anchor: Int, viewportHeight: CGFloat) {
        func content(for slot: GridSlot) -> Content {
            let sourceColumn = anchor % source.columns + slot.column
            let sourceRow = anchor / source.columns + slot.row
            let targetColumn = anchor % destination.columns + slot.column
            let targetRow = anchor / destination.columns + slot.row
            return Content(id: slot, source: source.item(column: sourceColumn, row: sourceRow),
                           destination: destination.item(column: targetColumn, row: targetRow),
                           start: source.frame(column: sourceColumn, row: sourceRow),
                           end: destination.frame(column: targetColumn, row: targetRow))
        }
        let focus = GridSlot(column: 0, row: 0)
        focalSlot = content(for: focus)
        let slots = source.visibleSlots(around: anchor, height: viewportHeight)
            .union(destination.visibleSlots(around: anchor, height: viewportHeight)).union([focus])
        contents = slots.sorted { ($0.row, $0.column) < ($1.row, $1.column) }.map(content(for:))
    }
}

/// Card surfaces may blend, but overlapping foreground labels would become illegible.
enum GridSlotContentFade {
    static func foregroundMultiplier(layerOpacity: CGFloat) -> CGFloat {
        layerOpacity > 0.5 ? (2 * layerOpacity - 1) / layerOpacity : 0
    }
}
