import SwiftUI
import UIKit
import WorkDomain

public struct GridCellPreview {
    let makeView: @MainActor () -> UIViewController
    let actions: [UIMenuElement]
    let open: @MainActor () -> Void

    @MainActor public init<Content: View>(@ViewBuilder content: @escaping () -> Content,
                                          actions: [UIMenuElement], open: @escaping @MainActor () -> Void) {
        self.makeView = {
            let controller = UIHostingController(rootView: content())
            controller.sizingOptions = .preferredContentSize
            return controller
        }
        self.actions = actions
        self.open = open
    }
}

public struct InteractiveGridView<Item: Identifiable, Cell: View, Header: View>: UIViewRepresentable where Item.ID: Hashable {
    public let items: [Item]
    @Binding public var columns: Int
    public let header: Header
    public let maximumColumns: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let cell: (Item, Int) -> Cell
    public let openAtMaximum: ((Item?) -> Void)?
    public let openAtMinimum: (() -> Void)?
    public let preview: ((Item) -> GridCellPreview)?
    public let inspect: ((Item?, CGPoint) -> Void)?
    public let select: ((Item) -> Void)?
    public let refresh: (() async -> Void)?

    public init(items: [Item], columns: Binding<Int>, maximumColumns: Int = 8, header: Header,
                openAtMaximum: ((Item?) -> Void)? = nil, openAtMinimum: (() -> Void)? = nil,
                preview: ((Item) -> GridCellPreview)? = nil, inspect: ((Item?, CGPoint) -> Void)? = nil,
                select: ((Item) -> Void)? = nil,
                @ViewBuilder cell: @escaping (Item, Int) -> Cell,
                refresh: (() async -> Void)? = nil) {
        self.items = items
        self._columns = columns
        self.maximumColumns = maximumColumns
        self.header = header
        self.openAtMaximum = openAtMaximum
        self.openAtMinimum = openAtMinimum
        self.preview = preview
        self.inspect = inspect
        self.select = select
        self.cell = cell
        self.refresh = refresh
    }
    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let collection = UICollectionView(frame: .zero, collectionViewLayout: coordinator.layout(columns))
        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.panGestureRecognizer.maximumNumberOfTouches = 1
        collection.dataSource = coordinator
        collection.delegate = coordinator
        collection.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        collection.register(HeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                            withReuseIdentifier: "header")
        if refresh != nil {
            let control = UIRefreshControl()
            control.addTarget(coordinator, action: #selector(Coordinator.refreshGrid), for: .valueChanged)
            collection.refreshControl = control
        }
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        pinch.delegate = coordinator
        pinch.cancelsTouchesInView = true
        collection.addGestureRecognizer(pinch)
        if inspect != nil {
            let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.inspectCell(_:)))
            hold.numberOfTouchesRequired = 1
            hold.delegate = coordinator
            hold.cancelsTouchesInView = true
            collection.addGestureRecognizer(hold)
            collection.panGestureRecognizer.require(toFail: hold)
            if select != nil {
                let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.selectCell(_:)))
                tap.require(toFail: hold)
                tap.require(toFail: pinch)
                collection.addGestureRecognizer(tap)
            }
        }
        coordinator.collection = collection
        return collection
    }

    public func updateUIView(_ collection: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let oldIDs = coordinator.parent.items.map(\.id)
        coordinator.parent = self
        let newIDs = items.map(\.id)
        if coordinator.isInspecting && oldIDs == newIDs && coordinator.currentColumns == columns { return }
        coordinator.invalidateHeader()
        if oldIDs != newIDs {
            coordinator.cancel()
            collection.reloadData()
        } else {
            for visibleCell in collection.visibleCells {
                guard let path = collection.indexPath(for: visibleCell), items.indices.contains(path.item) else { continue }
                visibleCell.contentConfiguration = UIHostingConfiguration { cell(items[path.item], columns) }.margins(.all, 0)
            }
            let headers = collection.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
            for case let view as HeaderView in headers { view.setContent(header) }
        }
        if coordinator.overlay == nil, coordinator.currentColumns != columns {
            coordinator.applyMenuDensity(columns, in: collection)
        }
        collection.collectionViewLayout.invalidateLayout()
    }

    public final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        var parent: InteractiveGridView
        weak var collection: UICollectionView?
        var currentColumns: Int
        fileprivate var isInspecting = false
        private struct DensityFrame {
            let geometry: GridSlotGeometry
            let offset: CGFloat
        }

        private struct Pinch {
            let itemIndex: Int
            let directItemID: Item.ID?
            let viewportSize: CGSize
            let headerHeight: CGFloat
            let focalPoint: GridPinchFocalPoint
            let timeline: GridDensityTimeline
            let frames: [Int: DensityFrame]
        }

        private var activePinch: Pinch?
        fileprivate var overlay: UIHostingController<GridSlotPresentation<Cell, Header>>?
        private var progress = GridSlotProgress()
        private var presentedColumns: Int?
        private var presentedTransition: GridSlotTransition?
        private var lastPoint: CGPoint?
        private var menuOrigin: (identifier: NSUUID, itemID: Item.ID, open: @MainActor () -> Void)?
        private var settleTask: Task<Void, Never>?
        private var measuredWidth: CGFloat?
        private var measuredHeight: CGFloat = 0
        init(_ parent: InteractiveGridView) {
            self.parent = parent
            currentColumns = parent.columns
        }

        fileprivate func layout(_ columns: Int) -> GridSlotLayout {
            let layout = GridSlotLayout(columns: columns)
            layout.measureHeader = { [weak self] width in self?.headerHeight(width: width) ?? 0 }
            return layout
        }

        fileprivate func invalidateHeader() { measuredWidth = nil }

        private func headerHeight(width: CGFloat) -> CGFloat {
            guard width != measuredWidth else { return measuredHeight }
            let controller = UIHostingController(rootView: parent.header)
            measuredHeight = controller.sizeThatFits(in: CGSize(width: max(0, width), height: .greatestFiniteMagnitude)).height + 12
            measuredWidth = width
            return measuredHeight
        }

        public func collectionView(_ c: UICollectionView, numberOfItemsInSection section: Int) -> Int { parent.items.count }
        public func collectionView(_ c: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = c.dequeueReusableCell(withReuseIdentifier: "cell", for: path)
            let item = parent.items[path.item]
            cell.contentConfiguration = UIHostingConfiguration { self.parent.cell(item, self.currentColumns) }.margins(.all, 0)
            return cell
        }
        public func collectionView(_ c: UICollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath) -> UICollectionReusableView {
            let view = c.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header", for: path) as! HeaderView
            view.setContent(parent.header)
            return view
        }
        public func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                                   point: CGPoint) -> UIContextMenuConfiguration? {
            guard activePinch == nil, overlay == nil, indexPaths.count == 1,
                  let index = indexPaths.first?.item, parent.items.indices.contains(index), let makePreview = parent.preview else { return nil }
            let item = parent.items[index]
            let preview = makePreview(item)
            let identifier = NSUUID()
            menuOrigin = (identifier, item.id, preview.open)
            return UIContextMenuConfiguration(identifier: identifier, previewProvider: preview.makeView) { _ in
                UIMenu(children: preview.actions)
            }
        }

        public func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                                   animator: any UIContextMenuInteractionCommitAnimating) {
            guard let origin = menuOrigin, configuration.identifier as? NSUUID == origin.identifier else { return }
            animator.addCompletion { [weak self] in
                guard let self, self.parent.items.contains(where: { $0.id == origin.itemID }) else { return }
                origin.open()
            }
        }

        public func collectionView(_ collectionView: UICollectionView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
                                   animator: (any UIContextMenuInteractionAnimating)?) {
            if configuration.identifier as? NSUUID == menuOrigin?.identifier { menuOrigin = nil }
        }

        // Cell-level recognizers wait for pinch. The collection owns its native menu interaction.

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer is UIPinchGestureRecognizer, let collection else { return false }
            return other.view !== collection && other.view?.isDescendant(of: collection) == true
        }
        @objc func inspectCell(_ recognizer: UILongPressGestureRecognizer) {
            guard let collection, activePinch == nil, overlay == nil else { return }
            let point = recognizer.location(in: collection)
            switch recognizer.state {
            case .began, .changed:
                guard let path = collection.indexPathForItem(at: point), parent.items.indices.contains(path.item) else { return }
                isInspecting = true
                parent.inspect?(parent.items[path.item], viewportPoint(point, in: collection))
            case .ended:
                isInspecting = false
            case .cancelled, .failed:
                isInspecting = false
                parent.inspect?(nil, .zero)
            default:
                break
            }
        }

        @objc func selectCell(_ recognizer: UITapGestureRecognizer) {
            guard let collection, !isInspecting, activePinch == nil, overlay == nil else { return }
            if let path = collection.indexPathForItem(at: recognizer.location(in: collection)),
               parent.items.indices.contains(path.item) {
                parent.select?(parent.items[path.item])
            } else {
                parent.inspect?(nil, .zero)
            }
        }

        @objc func refreshGrid() {
            Task {
                await parent.refresh?()
                collection?.refreshControl?.endRefreshing()
            }
        }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let collection else { return }
            switch recognizer.state {
            case .began:
                guard settleTask == nil else { return }
                isInspecting = false
                parent.inspect?(nil, .zero)
                let point = recognizer.location(in: collection)
                lastPoint = viewportPoint(point, in: collection)
                activePinch = makePinch(at: point, in: collection)
            case .changed:
                guard settleTask == nil else { return }
                lastPoint = viewportPoint(recognizer.location(in: collection), in: collection)
                presentPinch(at: recognizer.scale, in: collection)
            case .ended:
                guard settleTask == nil else { return }
                settle(at: recognizer.scale, in: collection)
            case .cancelled, .failed:
                cancel()
            default:
                break
            }
        }

        private func viewportPoint(_ point: CGPoint, in collection: UICollectionView) -> CGPoint {
            CGPoint(x: point.x - collection.contentOffset.x, y: point.y - collection.contentOffset.y)
        }

        private func nearestVisibleItem(to point: CGPoint, in collection: UICollectionView) -> IndexPath? {
            collection.indexPathsForVisibleItems.compactMap { path in
                collection.layoutAttributesForItem(at: path).map { (path, hypot($0.center.x - point.x, $0.center.y - point.y)) }
            }.min { $0.1 < $1.1 }?.0
        }

        fileprivate func applyMenuDensity(_ columns: Int, in collection: UICollectionView) {
            let point = CGPoint(x: collection.bounds.midX, y: collection.bounds.midY)
            let path = collection.indexPathForItem(at: point) ?? nearestVisibleItem(to: point, in: collection)
            let oldFrame = path.flatMap { collection.layoutAttributesForItem(at: $0)?.frame }
            let oldOffset = collection.contentOffset.y
            currentColumns = columns
            collection.setCollectionViewLayout(layout(columns), animated: false)
            collection.layoutIfNeeded()
            if let path, let oldFrame, let newFrame = collection.layoutAttributesForItem(at: path)?.frame {
                let minOffset = -collection.adjustedContentInset.top
                let maxOffset = max(minOffset, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
                let offset = min(maxOffset, max(minOffset, oldOffset + newFrame.midY - oldFrame.midY))
                collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: offset), animated: false)
            }
        }

        private func makePinch(at point: CGPoint, in collection: UICollectionView) -> Pinch? {
            guard let current = collection.collectionViewLayout as? GridSlotLayout else { return nil }
            let directPath = collection.indexPathForItem(at: point)
            guard let path = directPath ?? nearestVisibleItem(to: point, in: collection), parent.items.indices.contains(path.item) else { return nil }
            let size = collection.bounds.size
            let count = parent.items.count
            let width = size.width - 2 * GridSlotLayout.horizontalInset
            let originalOffset = collection.contentOffset.y
            let original = current.geometry(width: size.width, count: count, offset: originalOffset)
            let originalFrame = original.frame(column: path.item % currentColumns, row: path.item / currentColumns)
            guard originalFrame.width > 0 else { return nil }
            let focalPoint = GridPinchFocalPoint(frame: originalFrame, gesturePoint: viewportPoint(point, in: collection))
            let anchorY = originalFrame.midY
            let minOffset = -collection.adjustedContentInset.top
            var stops: [GridDensityTimeline.Stop] = []
            var frames: [Int: DensityFrame] = [:]
            for columns in GridDensity.levels where columns <= parent.maximumColumns {
                let endpoint = layout(columns)
                endpoint.headerHeight = current.headerHeight
                let grid = endpoint.geometry(width: size.width, count: count)
                let itemY = grid.frame(column: path.item % columns, row: path.item / columns).midY
                let maxOffset = max(minOffset, endpoint.height(width: size.width, count: count) - size.height + collection.adjustedContentInset.bottom)
                let offset = columns == currentColumns ? originalOffset : CGFloat(GridPinchGeometry.verticalOffset(
                    itemCenter: Double(itemY), viewportCenter: Double(anchorY), minimum: Double(minOffset), maximum: Double(maxOffset)))
                stops.append(.init(columns: columns, cellWidth: grid.size))
                frames[columns] = DensityFrame(geometry: endpoint.geometry(width: size.width, count: count, offset: offset), offset: offset)
                if GridDensity.isAtMaximum(columns: columns, width: Double(width), maxCellWidth: Double(GridSlotLayout.maxCellWidth)) { break }
            }
            guard let timeline = GridDensityTimeline(stops: stops, initialColumns: currentColumns) else { return nil }
            return Pinch(itemIndex: path.item, directItemID: directPath.map { parent.items[$0.item].id }, viewportSize: size,
                         headerHeight: current.headerHeight, focalPoint: focalPoint, timeline: timeline, frames: frames)
        }

        private func presentPinch(at scale: CGFloat, in collection: UICollectionView) {
            guard let pinch = activePinch else { return }
            guard abs(pinch.viewportSize.width - collection.bounds.width) < 0.5 else {
                cancel()
                return
            }
            overlay?.view.frame = collection.bounds
            guard let position = pinch.timeline.position(at: scale), abs(scale - 1) > 0.01 || overlay != nil else { return }
            if presentedColumns != position.lower.columns {
                presentInterval(position, pinch: pinch, in: collection)
            }
            updatePresentation(position, pinch: pinch)
        }

        private func updatePresentation(_ position: GridDensityTimeline.Position, pinch: Pinch) {
            guard let lastPoint, let presentedTransition else { return }
            progress.value = position.progress
            progress.translation = pinch.focalPoint.translation(
                frame: presentedTransition.focalSlot.frame(progress: position.progress), gesturePoint: lastPoint)
        }

        private func presentInterval(_ position: GridDensityTimeline.Position, pinch: Pinch, in collection: UICollectionView) {
            let lower = position.lower.columns
            let upper = position.upper.columns
            guard let source = pinch.frames[lower], let destination = pinch.frames[upper] else { return }
            let transition = GridSlotTransition(source: source.geometry, destination: destination.geometry,
                                                anchor: pinch.itemIndex, viewportHeight: pinch.viewportSize.height)
            let items = parent.items
            let cell = parent.cell
            let previous = overlay
            progress = GridSlotProgress()
            presentedTransition = transition
            updatePresentation(position, pinch: pinch)
            let controller = UIHostingController(rootView: GridSlotPresentation(transition: transition, progress: progress,
                sourceColumns: lower, targetColumns: upper, sourceOffset: source.offset, targetOffset: destination.offset,
                headerHeight: pinch.headerHeight, header: parent.header, cell: { cell(items[$0], $1) }))
            controller.view.isUserInteractionEnabled = false
            controller.view.accessibilityElementsHidden = true
            controller.view.frame = collection.bounds
            collection.addSubview(controller.view)
            previous?.view.removeFromSuperview()
            overlay = controller
            presentedColumns = lower
        }

        private func settle(at scale: CGFloat, in collection: UICollectionView) {
            guard let pinch = activePinch else { return }
            presentPinch(at: scale, in: collection)
            guard activePinch != nil else { return }
            if currentColumns == parent.maximumColumns && scale < 0.8, let openAtMinimum = parent.openAtMinimum {
                cancel()
                openAtMinimum()
                return
            }
            let maximum = pinch.timeline.stops.last
            let threshold: CGFloat = maximum?.columns == currentColumns ? 1.12 : 1.01
            let reachedMaximum = scale > threshold && (maximum?.cellWidth ?? .infinity) <= pinch.timeline.initialWidth * scale
            let itemToOpen = pinch.directItemID.flatMap { id in parent.items.first { $0.id == id } }
            guard let overlay, let position = pinch.timeline.position(at: scale), let frame = pinch.frames[position.nearest.columns] else {
                cancel()
                if reachedMaximum { parent.openAtMaximum?(itemToOpen) }
                return
            }
            let columns = position.nearest.columns
            let endpoint: CGFloat = columns == position.upper.columns ? 1 : 0
            let finish = { [weak self, weak collection, weak overlay] in
                guard let self, let collection, let overlay, self.overlay === overlay else { return }
                self.finishTransition(to: columns, offset: frame.offset, in: collection)
                if reachedMaximum { self.parent.openAtMaximum?(itemToOpen) }
            }
            let translation = progress.translation
            let needsAlignment = hypot(translation.width, translation.height) > 0.5
            guard !parent.reduceMotion, needsAlignment || abs(progress.value - endpoint) > 0.005 else {
                finish()
                return
            }
            let duration = Duration.milliseconds(170)
            withAnimation(.easeOut(duration: 0.17)) {
                progress.value = endpoint
                progress.translation = .zero
            }
            // The collection owns commit timing. Its hosting view can leave the hierarchy
            // during a safe-area change, so a SwiftUI completion alone cannot unblock input.
            settleTask = Task {
                do { try await Task.sleep(for: duration) } catch { return }
                finish()
            }
        }

        private func finishTransition(to columns: Int, offset: CGFloat, in collection: UICollectionView) {
            if currentColumns != columns {
                currentColumns = columns
                UIView.performWithoutAnimation {
                    collection.setCollectionViewLayout(layout(columns), animated: false)
                    collection.layoutIfNeeded()
                    collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: offset), animated: false)
                    collection.layoutIfNeeded()
                }
                parent.columns = columns
            }
            cancel()
        }

        fileprivate func cancel() {
            overlay?.view.removeFromSuperview()
            overlay = nil
            activePinch = nil
            presentedColumns = nil
            presentedTransition = nil
            lastPoint = nil
            settleTask?.cancel()
            settleTask = nil
            progress = GridSlotProgress()
        }
    }
}
private final class HeaderView: UICollectionReusableView {
    private var hosting: UIHostingController<AnyView>?

    func setContent<Content: View>(_ content: Content) {
        if let hosting {
            hosting.rootView = AnyView(content)
            return
        }
        let controller = UIHostingController(rootView: AnyView(content))
        let contentView = controller.view!
        contentView.backgroundColor = .clear
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        let inset = GridSlotLayout.horizontalInset
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        hosting = controller
    }
}
