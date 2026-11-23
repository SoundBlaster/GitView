import UIKit

final class GridSlotLayout: UICollectionViewLayout {
    static let horizontalInset: CGFloat = 16
    static let spacing: CGFloat = 4
    static let maxCellWidth: CGFloat = 320

    let columns: Int
    var measureHeader: (CGFloat) -> CGFloat = { _ in 0 }
    var headerHeight: CGFloat = 0

    init(columns: Int) {
        self.columns = columns
        super.init()
    }

    required init?(coder: NSCoder) { return nil }

    override func prepare() {
        guard let collectionView, collectionView.bounds.width > 0 else { return }
        headerHeight = measureHeader(collectionView.bounds.width - 2 * Self.horizontalInset)
    }

    func geometry(width: CGFloat, count: Int, offset: CGFloat = 0) -> GridSlotGeometry {
        let available = width - 2 * Self.horizontalInset - CGFloat(columns - 1) * Self.spacing
        let side = max(0, min(Self.maxCellWidth, available / CGFloat(columns)))
        return GridSlotGeometry(columns: columns, count: count, size: side, spacing: Self.spacing,
                                left: Self.horizontalInset + max(0, available - CGFloat(columns) * side) / 2, top: headerHeight - offset)
    }

    func height(width: CGFloat, count: Int) -> CGFloat {
        let grid = geometry(width: width, count: count)
        let rows = (count + columns - 1) / columns
        return headerHeight + max(0, CGFloat(rows) * grid.step - Self.spacing) + Self.horizontalInset
    }

    override var collectionViewContentSize: CGSize {
        guard let collectionView, collectionView.numberOfSections > 0 else { return .zero }
        let width = collectionView.bounds.width
        return CGSize(width: width, height: height(width: width, count: collectionView.numberOfItems(inSection: 0)))
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let collectionView, collectionView.numberOfSections > 0 else { return [] }
        let count = collectionView.numberOfItems(inSection: 0)
        let grid = geometry(width: collectionView.bounds.width, count: count)
        let header = layoutAttributesForSupplementaryView(ofKind: UICollectionView.elementKindSectionHeader,
                                                          at: IndexPath(item: 0, section: 0))
        var result = header.map { $0.frame.intersects(rect) ? [$0] : [] } ?? []
        guard grid.step > 0, count > 0 else { return result }
        let first = max(0, Int(floor((rect.minY - grid.top) / grid.step)))
        let last = min((count - 1) / columns, Int(floor((rect.maxY - grid.top) / grid.step)))
        guard first <= last else { return result }
        for index in (first * columns)..<min(count, (last + 1) * columns) {
            if let attributes = layoutAttributesForItem(at: IndexPath(item: index, section: 0)), attributes.frame.intersects(rect) {
                result.append(attributes)
            }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let collectionView, collectionView.numberOfSections > 0 else { return nil }
        let grid = geometry(width: collectionView.bounds.width, count: collectionView.numberOfItems(inSection: 0))
        guard indexPath.item < grid.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = grid.frame(column: indexPath.item % columns, row: indexPath.item / columns)
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let collectionView, headerHeight > 0 else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: kind, with: indexPath)
        attributes.frame = CGRect(x: 0, y: 0, width: collectionView.bounds.width, height: headerHeight)
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        collectionView?.bounds.size != newBounds.size
    }
}
