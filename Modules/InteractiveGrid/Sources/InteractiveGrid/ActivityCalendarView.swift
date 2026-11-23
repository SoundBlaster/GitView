import SwiftUI
import UIKit

public struct CalendarActivityEvent: Identifiable, Hashable {
    public enum Kind: Hashable { case pullRequest, issue }
    public let id: String
    public let workID: String
    public let kind: Kind
    public let date: Date
    public let reference: String
    public let title: String
    public let repository: String
    public let author: String?
    public let action: String

    public init(id: String, workID: String, kind: Kind, date: Date, reference: String,
                title: String, repository: String, author: String?, action: String) {
        self.id = id
        self.workID = workID
        self.kind = kind
        self.date = date
        self.reference = reference
        self.title = title
        self.repository = repository
        self.author = author
        self.action = action
    }
}

// MARK: - Activity calendar

@MainActor
public struct ActivityCalendarView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: AZModel
    @State private var showAccessibleList = false
    private let events: [CalendarActivityEvent]
    private let sourceURL: (String) -> URL?
    private let openEvent: (String) -> Void

    public init(events: [CalendarActivityEvent], sourceURL: @escaping (String) -> URL? = { _ in nil },
                openEvent: @escaping (String) -> Void) {
        self.events = events
        self.sourceURL = sourceURL
        self._model = StateObject(wrappedValue: AZModel(events: events))
        self.openEvent = openEvent
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    Color(.systemBackground)

                    Canvas { context, size in
                        AZPainter.draw(
                            context: &context, size: size,
                            scene: model.scene, days: model.days,
                            selection: model.selection
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    AZGestureSurface(model: model)
                        .accessibilityLabel("Repository activity")
                        .accessibilityHint("Use the zoom slider or the events list")
                        .accessibilityIdentifier("activity.surface")

                    if let selection = model.selection {
                        GridInspectionLayout(anchor: model.detailPoint) {
                            detailCard(selection)
                        }
                    } else {
                        Text("Pinch a day to zoom · hold a cell for details")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .onAppear { model.resize(geometry.size) }
                .onChange(of: geometry.size) { _, size in model.resize(size) }
            }
            controls
        }
        .background(Color(.systemBackground))
        .onChange(of: events) { model.updateEvents(events) }
        .onChange(of: scenePhase) {
            if scenePhase == .active { model.refreshCalendarIfNeeded(events: events) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            model.refreshCalendarIfNeeded(events: events)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.refreshCalendarIfNeeded(events: events)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.refreshCalendarIfNeeded(events: events)
        }
        .onDisappear { model.stop() }
        .sheet(isPresented: $showAccessibleList) {
            NavigationStack {
                List {
                    if model.eventCount == 0 {
                        Text("No saved events in this period. History is incomplete.")
                    }
                    ForEach(model.days.reversed()) { day in
                        if !day.events.isEmpty {
                            Section(day.fullDate) {
                                ForEach(day.events) { event in
                                    Button {
                                        showAccessibleList = false
                                        openEvent(event.workID)
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text(event.reference)
                                            Text(event.title).font(.caption)
                                        }
                                    }
                                    .accessibilityIdentifier("activity.event.\(event.id)")
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Activity events")
                .toolbar { Button("Done") { showAccessibleList = false } }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Saved events: \(model.eventCount) · History incomplete")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Known openings, closures and merges")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Events", systemImage: "list.bullet") { showAccessibleList = true }
            Button("Overview") { model.reset() }
                .buttonStyle(.bordered)
                .accessibilityLabel("Return to calendar overview")
        }
        .padding(16)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { model.scene.zoom },
                        set: { model.setControlZoom($0) }
                    ),
                    in: model.minimumZoom...AZLayout.maximumZoom,
                    onEditingChanged: { model.controlZoomEditing($0) }
                )
                .tint(.mint)
                .accessibilityLabel("Activity zoom")
                Image(systemName: "plus.magnifyingglass")
                    .foregroundStyle(.secondary)
                Text(model.zoomLabel)
                    .font(.caption.monospacedDigit())
                    .frame(width: 50, alignment: .trailing)
            }

            HStack(spacing: 12) {
                ForEach([AZKind.pullRequest, .issue], id: \.self) { kind in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(kind.color)
                            .frame(width: 8, height: 8)
                        Text(kind.shortName).font(.caption2)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)

            HStack {
                Text(model.scene.layout.reveal < 0.5 ? "Days" : "Events within days")
                Spacer()
                Text("Pinch · Pan · Hold")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private func detailCard(_ selection: AZSelection) -> some View {
        let day = model.days[selection.day]
        let event = selection.event.map { day.events[$0] }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event?.reference ?? day.shortDate)
                        .font(.headline.monospaced())
                        .foregroundStyle(event?.kind.color ?? .mint)
                    Text(day.fullDate)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.selection.date")
                }
                Spacer(minLength: 8)
                Button { model.dismissDetails() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Close details")
            }

            if let event {
                Text(event.title).font(.subheadline.bold()).lineLimit(3)
                Text(event.detail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3)
                HStack {
                    if !event.author.isEmpty {
                        Label(event.author, systemImage: "person.crop.circle")
                    }
                    Spacer()
                    Text(event.time).monospacedDigit()
                }
                .font(.caption)
                Text(event.statistics)
                    .font(.caption.monospaced())
                    .foregroundStyle(event.kind.color)
                HStack {
                    Button("Open in GitGrid", systemImage: "doc.text") { openEvent(event.workID) }
                    if let link = sourceURL(event.workID) {
                        Button("Copy link", systemImage: "link") { UIPasteboard.general.url = link }
                        ShareLink(item: link)
                        Link(destination: link) {
                            Label("Open on GitHub", systemImage: "arrow.up.right.square")
                        }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
            } else {
                Text("Saved events: \(day.events.count)")
                    .font(.subheadline.bold())
                Text(day.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(day.events.isEmpty
                     ? "No saved events for this day. Activity may be missing."
                     : "Zoom in to see saved events.")
                    .font(.caption)
            }
            Text("Saved history is incomplete")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: 400, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
    }
}

// MARK: - Detail callout placement

/// Places the detail card next to the held point so the hand does not cover it:
/// above the finger like a system callout, flipping below only near the top edge.
public struct GridInspectionLayout: Layout {
    private let anchor: CGPoint
    private let maximumWidth: CGFloat
    private let margin: CGFloat = 12
    private let clearanceAbove: CGFloat = 36
    private let clearanceBelow: CGFloat = 72

    public init(anchor: CGPoint, maximumWidth: CGFloat = 400) {
        self.anchor = anchor
        self.maximumWidth = maximumWidth
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let width = max(0, min(maximumWidth, bounds.width - 2 * margin))
        let size = card.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let point = CGPoint(x: bounds.minX + anchor.x, y: bounds.minY + anchor.y)

        let roomAbove = point.y - clearanceAbove - (bounds.minY + margin)
        let roomBelow = (bounds.maxY - margin) - (point.y + clearanceBelow)
        var y: CGFloat
        if size.height <= roomAbove || roomAbove >= roomBelow {
            y = point.y - clearanceAbove - size.height
        } else {
            y = point.y + clearanceBelow
        }
        y = azClamp(y, bounds.minY + margin, max(bounds.minY + margin, bounds.maxY - margin - size.height))
        let x = azClamp(point.x - size.width / 2, bounds.minX + margin,
                        max(bounds.minX + margin, bounds.maxX - margin - size.width))
        card.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
    }
}

// MARK: - Stable, deterministic demo data

private enum AZKind: Int, CaseIterable {
    case pullRequest, issue

    var color: Color {
        switch self {
        case .pullRequest: return Color(.systemPurple)
        case .issue: return Color(.systemOrange)
        }
    }

    var shortName: String {
        switch self {
        case .pullRequest: return "PR"
        case .issue: return "Issue"
        }
    }

    var glyph: String {
        switch self {
        case .pullRequest: return "PR"
        case .issue: return "!"
        }
    }
}

private struct AZEvent: Identifiable {
    let id: String
    let workID: String
    let kind: AZKind
    let reference: String
    let title: String
    let detail: String
    let author: String
    let time: String
    let statistics: String
}

private struct AZDay: Identifiable {
    let id: Int
    let date: Date
    let isToday: Bool
    let shortDate: String
    let fullDate: String
    let month: String
    let events: [AZEvent]

    var summary: String {
        AZKind.allCases.map { kind in
            "\(kind.shortName): \(events.filter { $0.kind == kind }.count)"
        }.joined(separator: "   ·   ")
    }

    static func make(events: [CalendarActivityEvent], now: Date = .now, calendar: Calendar = .current) -> [AZDay] {
        let today = calendar.startOfDay(for: now)
        let currentWeekday = calendar.component(.weekday, from: today)
        let mondayOffset = (currentWeekday + 5) % 7
        let thisMonday = calendar.date(byAdding: .day, value: -mondayOffset, to: today)!
        let start = calendar.date(byAdding: .weekOfYear, value: -25, to: thisMonday)!
        let grouped = Dictionary(grouping: events) { calendar.startOfDay(for: $0.date) }
        let short = DateFormatter()
        short.locale = .current
        short.timeZone = calendar.timeZone
        short.setLocalizedDateFormatFromTemplate("d MMM")
        let full = DateFormatter()
        full.locale = .current
        full.timeZone = calendar.timeZone
        full.dateStyle = .full
        let month = DateFormatter()
        month.locale = .current
        month.timeZone = calendar.timeZone
        month.setLocalizedDateFormatFromTemplate("MMM")
        return (0..<(26 * 7)).map { index in
            let date = calendar.date(byAdding: .day, value: index, to: start)!
            let dayEvents = (grouped[date] ?? []).sorted { $0.date < $1.date }.map { event in
                AZEvent(id: event.id, workID: event.workID,
                        kind: event.kind == .pullRequest ? .pullRequest : .issue,
                        reference: event.reference, title: event.title, detail: event.repository,
                        author: event.author ?? "", time: event.date.formatted(date: .omitted, time: .shortened),
                        statistics: event.action)
            }
            return AZDay(id: index, date: date, isToday: date == today, shortDate: short.string(from: date),
                         fullDate: full.string(from: date), month: month.string(from: date), events: dayEvents)
        }
    }
}

// MARK: - Pure geometry: layout returns final points, not unscaled world units

private struct AZDayFrame {
    let frame: CGRect
    let events: [CGRect]
}

private struct AZLayout {
    static let maximumZoom = log2(520.0 / 20.0)
    // Stable layouts a released pinch settles on (besides the fitted overview):
    // largest heatmap before events appear, then each pure column count 6...2.
    // Every side here is outside the reveal and reflow transitions below.
    static let checkpointZooms: [Double] = [36, 96, 150, 240, 350].map { log2($0 / 20) } + [maximumZoom]
    let days: [AZDayFrame]
    let contentSize: CGSize
    let reveal: CGFloat
    let side: CGFloat

    init(data: [AZDay], zoom: Double) {
        // Locals keep closures below from capturing a partially initialized self.
        let side = CGFloat(20 * pow(2, zoom))
        let reveal = azSmooth(36, 96, side)
        self.side = side
        self.reveal = reveal
        let dayGap = 2 + 0.045 * side
        let padding = azClamp(side * 0.04, 4, 14)
        let eventGap = azClamp(side * 0.018, 1.2, 8)
        let header: CGFloat = 26
        let innerWidth = max(1, side - padding * 2)
        let transition = Self.columns(at: side)
        var heights: [CGFloat] = []
        var localEvents: [[CGRect]] = []
        var rowHeights = Array(repeating: side, count: 7)

        for day in data {
            let count = day.events.count
            func grid(_ columns: Int) -> (height: CGFloat, frames: [CGRect]) {
                let tile = max(0.1, (innerWidth - CGFloat(columns - 1) * eventGap) / CGFloat(columns))
                let rows = max(1, (count + columns - 1) / columns)
                let height = max(side, padding * 2 + header + CGFloat(rows) * tile + CGFloat(rows - 1) * eventGap)
                let frames = (0..<count).map { i in
                    CGRect(
                        x: padding + CGFloat(i % columns) * (tile + eventGap),
                        y: padding + header + CGFloat(i / columns) * (tile + eventGap),
                        width: tile, height: tile
                    )
                }
                return (height, frames)
            }
            let from = grid(transition.from)
            let to = grid(transition.to)
            let expandedHeight = azMix(from.height, to.height, transition.progress)
            let height = azMix(side, expandedHeight, reveal)
            heights.append(height)
            rowHeights[day.id % 7] = max(rowHeights[day.id % 7], height)

            // Children exist even when hidden: a zoom-out event anchor never disappears.
            // Collapsed child rectangles partition the parent day before unfolding.
            let collapsedColumns = max(1, min(6, count))
            let collapsedRows = max(1, (count + collapsedColumns - 1) / collapsedColumns)
            let frames = (0..<count).map { i -> CGRect in
                let collapsed = CGRect(
                    x: CGFloat(i % collapsedColumns) * side / CGFloat(collapsedColumns),
                    y: CGFloat(i / collapsedColumns) * side / CGFloat(collapsedRows),
                    width: side / CGFloat(collapsedColumns), height: side / CGFloat(collapsedRows)
                )
                let expanded = azMix(from.frames[i], to.frames[i], transition.progress)
                return azMix(collapsed, expanded, reveal)
            }
            localEvents.append(frames)
        }

        var rowOrigins: [CGFloat] = []
        var y: CGFloat = 28
        for height in rowHeights {
            rowOrigins.append(y)
            y += height + dayGap
        }
        let columns = max(1, (data.count + 6) / 7)
        days = data.indices.map { i in
            let origin = CGPoint(x: 32 + CGFloat(i / 7) * (side + dayGap), y: rowOrigins[i % 7])
            return AZDayFrame(
                frame: CGRect(origin: origin, size: CGSize(width: side, height: heights[i])),
                events: localEvents[i].map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            )
        }
        contentSize = CGSize(
            width: 32 + CGFloat(columns) * side + CGFloat(columns - 1) * dayGap + 12,
            height: y - dayGap + 12
        )
    }

    // Continuous 6 -> 5 -> 4 -> 3 -> 2 columns, with matching geometry at every boundary.
    // Reflow starts at 96, where reveal completes, so the 6-column checkpoint is clean.
    private static func columns(at side: CGFloat) -> (from: Int, to: Int, progress: CGFloat) {
        let widths: [CGFloat] = [96, 150, 240, 350, 480]
        let counts = [6, 5, 4, 3, 2]
        if side <= widths[0] { return (6, 6, 0) }
        for i in 0..<(widths.count - 1) where side < widths[i + 1] {
            return (counts[i], counts[i + 1], azSmooth(widths[i], widths[i + 1], side))
        }
        return (2, 2, 0)
    }

    func frame(for selection: AZSelection) -> CGRect {
        if let event = selection.event { return days[selection.day].events[event] }
        return days[selection.day].frame
    }

    func hitTest(_ point: CGPoint, includingDayBackground: Bool = true) -> AZSelection? {
        for i in days.indices.reversed() where days[i].frame.contains(point) {
            let day = days[i]
            // Reverse paint order: if reflowing rectangles cross, select the top one.
            if reveal > 0.55 {
                for j in day.events.indices.reversed() where day.events[j].contains(point) {
                    return AZSelection(day: i, event: j)
                }
                // In an expanded day, the header remains a day target. The spaces among
                // its event cards can anchor zoom, but they are not inspection targets.
                if !includingDayBackground, let firstEvent = day.events.first, point.y >= firstEvent.minY {
                    return nil
                }
            }
            return AZSelection(day: i, event: nil)
        }
        return nil
    }
}

private struct AZSelection: Equatable {
    let day: Int
    let event: Int?
}

private struct AZAnchor {
    // Indices are stable because this prototype keeps one immutable dataset.
    // A live data source should store Day.ID / Event.ID and resolve them in layout.
    let selection: AZSelection
    let unitPoint: CGPoint

    func point(in layout: AZLayout) -> CGPoint {
        let rect = layout.frame(for: selection)
        return CGPoint(x: rect.minX + unitPoint.x * rect.width, y: rect.minY + unitPoint.y * rect.height)
    }
}

private struct AZScene {
    var zoom: Double
    var translation: CGPoint
    var layout: AZLayout
}

private struct AZSnap {
    let target: Double
    let startZoom: Double
    let anchor: AZAnchor
    // The anchor travels from `fromPoint` to `toPoint` in step with zoom progress;
    // they are equal for pinch/slider settles, so the anchor stays put.
    var fromPoint: CGPoint
    var toPoint: CGPoint

    func screenPoint(at zoom: Double) -> CGPoint {
        let span = target - startZoom
        let t = abs(span) < 1e-6 ? 1 : CGFloat(max(0, min(1, (zoom - startZoom) / span)))
        return CGPoint(x: azMix(fromPoint.x, toPoint.x, t), y: azMix(fromPoint.y, toPoint.y, t))
    }
}

// CADisplayLink retains its target; the proxy keeps the model out of that cycle.
private final class AZDisplayLinkProxy: NSObject {
    let tick: (CADisplayLink) -> Void
    init(tick: @escaping (CADisplayLink) -> Void) { self.tick = tick }
    @objc func step(_ link: CADisplayLink) { tick(link) }
}

// MARK: - Camera and interaction state

@MainActor
private final class AZModel: ObservableObject {
    private(set) var days: [AZDay]
    @Published private(set) var scene: AZScene
    @Published private(set) var selection: AZSelection?
    /// Where the finger last held, in the gesture surface's coordinates.
    @Published private(set) var detailPoint: CGPoint = .zero
    @Published private(set) var minimumZoom: Double = -1
    private var viewport: CGSize = .zero
    private var today: Date
    private var timeZone: TimeZone
    private var pinchAnchor: AZAnchor?
    private var pinchStartZoom: Double = 0
    // Screen point fixed at pinch start: finger drift during a pinch must not pan the grid.
    private var pinchScreenPoint: CGPoint = .zero
    private var controlAnchor: AZAnchor?
    private var snap: AZSnap?
    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    var isPinching: Bool { pinchAnchor != nil }
    var eventCount: Int { days.reduce(0) { $0 + $1.events.count } }
    var zoomLabel: String { String(format: "%.1f×", pow(2, scene.zoom - minimumZoom)) }

    init(events: [CalendarActivityEvent]) {
        let now = Date.now
        let calendar = Calendar.current
        today = calendar.startOfDay(for: now)
        timeZone = calendar.timeZone
        let data = AZDay.make(events: events, now: now, calendar: calendar)
        days = data
        scene = AZScene(zoom: 0, translation: .zero, layout: AZLayout(data: data, zoom: 0))
    }

    func refreshCalendarIfNeeded(events: [CalendarActivityEvent]) {
        let now = Date.now
        let calendar = Calendar.current
        guard today != calendar.startOfDay(for: now) || timeZone != calendar.timeZone else { return }
        updateEvents(events, now: now, calendar: calendar)
    }

    func updateEvents(_ events: [CalendarActivityEvent], now: Date = .now, calendar: Calendar = .current) {
        let nextToday = calendar.startOfDay(for: now)
        let next = AZDay.make(events: events, now: now, calendar: calendar)
        let windowChanged = days.first?.date != next.first?.date
        today = nextToday
        timeZone = calendar.timeZone

        // At the full overview the newest week must stay inside the viewport.
        // At closer scales retain the date and event identity the user was inspecting.
        if windowChanged && abs(scene.zoom - minimumZoom) < 0.01 && !isPinching {
            days = next
            reset()
            return
        }

        let pin = selection.map { ($0, days[$0.day]) }
        let previousAnchor = makeAnchor(at: center)
        let anchorDay = days[previousAnchor.selection.day]
        guard let dayIndex = next.firstIndex(where: { $0.date == anchorDay.date }) else {
            days = next
            reset()
            return
        }
        let eventID = previousAnchor.selection.event.map { anchorDay.events[$0].id }
        let eventIndex = next[dayIndex].events.firstIndex { $0.id == eventID }
        let anchor = AZAnchor(selection: AZSelection(day: dayIndex, event: eventIndex), unitPoint: previousAnchor.unitPoint)
        pinchAnchor = nil
        controlAnchor = nil
        cancelSnap()
        days = next
        if let (selected, day) = pin, let index = next.firstIndex(where: { $0.date == day.date }) {
            if let item = selected.event {
                selection = next[index].events.firstIndex { $0.id == day.events[item].id }.map {
                    AZSelection(day: index, event: $0)
                }
            } else {
                selection = AZSelection(day: index, event: nil)
            }
        } else {
            selection = nil
        }
        applyZoom(scene.zoom, anchor: anchor, screenPoint: center)
    }

    func resize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != viewport else { return }
        let wasInitialized = viewport != .zero
        let anchor = wasInitialized ? makeAnchor(at: center) : nil
        let settledZoom = snap?.target ?? scene.zoom
        viewport = size
        let weeks = CGFloat((days.count + 6) / 7)
        let fitSide = max(2, (size.width - 48 - 2 * (weeks - 1)) / (weeks + 0.045 * (weeks - 1)))
        minimumZoom = min(0, log2(Double(fitSide / 20)))
        // A rotation cancels old gesture anchors expressed in the old viewport.
        pinchAnchor = nil
        controlAnchor = nil
        cancelSnap()
        if let anchor {
            // The overview checkpoint moves with the viewport; stay on a checkpoint.
            applyZoom(nearestCheckpoint(to: settledZoom), anchor: anchor, screenPoint: center)
        } else {
            reset()
        }
    }

    func reset() {
        pinchAnchor = nil
        controlAnchor = nil
        cancelSnap()
        selection = nil
        let layout = AZLayout(data: days, zoom: minimumZoom)
        scene = AZScene(zoom: minimumZoom, translation: centeredTranslation(for: layout), layout: layout)
    }

    private func centeredTranslation(for layout: AZLayout) -> CGPoint {
        CGPoint(x: (viewport.width - layout.contentSize.width) / 2,
                y: (viewport.height - layout.contentSize.height) / 2)
    }

    /// Double tap: one checkpoint deeper around the tapped point;
    /// from the deepest level, back to the centered overview.
    func zoomOneLevel(at point: CGPoint) {
        guard !isPinching else { return }
        selection = nil
        controlAnchor = nil
        let current = snap?.target ?? scene.zoom
        let anchor = makeAnchor(at: point)
        if let next = checkpoints.first(where: { $0 > current + 0.01 }) {
            settle(to: next, anchor: anchor, screenPoint: point)
        } else {
            let layout = AZLayout(data: days, zoom: minimumZoom)
            let target = anchor.point(in: layout)
            let translation = centeredTranslation(for: layout)
            settle(to: minimumZoom, anchor: anchor, screenPoint: point,
                   finalScreenPoint: CGPoint(x: target.x + translation.x, y: target.y + translation.y))
        }
    }

    func beginPinch(at point: CGPoint) {
        selection = nil
        controlAnchor = nil
        cancelSnap() // Fingers catch the layout wherever the settle animation is.
        pinchStartZoom = scene.zoom
        pinchScreenPoint = point
        pinchAnchor = makeAnchor(at: point)
    }

    func updatePinch(scale: CGFloat) {
        guard let anchor = pinchAnchor, scale.isFinite, scale > 0 else { return }
        applyZoom(pinchStartZoom + log2(Double(scale)), anchor: anchor, screenPoint: pinchScreenPoint)
    }

    /// `zoomVelocity` is in zoom levels (log2 of scale) per second at release.
    func endPinch(zoomVelocity: Double) {
        guard let anchor = pinchAnchor else { return }
        pinchAnchor = nil
        // A flick carries the layout towards the next checkpoint in its direction.
        let velocity = zoomVelocity.isFinite ? max(-12, min(12, zoomVelocity)) : 0
        let projected = scene.zoom + velocity * 0.2
        settle(to: nearestCheckpoint(to: projected), anchor: anchor, screenPoint: pinchScreenPoint)
    }

    func pan(by delta: CGPoint) {
        guard !isPinching else { return }
        selection = nil
        if snap != nil {
            // Keep settling while panning: the anchor follows the finger.
            snap?.fromPoint.x += delta.x
            snap?.fromPoint.y += delta.y
            snap?.toPoint.x += delta.x
            snap?.toPoint.y += delta.y
        }
        var next = scene
        next.translation.x += delta.x
        next.translation.y += delta.y
        scene = next
    }

    func controlZoomEditing(_ editing: Bool) {
        if editing {
            selection = nil
            cancelSnap()
            controlAnchor = makeAnchor(at: center)
        } else {
            let anchor = controlAnchor ?? makeAnchor(at: center)
            controlAnchor = nil
            settle(to: nearestCheckpoint(to: scene.zoom), anchor: anchor, screenPoint: center)
        }
    }

    func setControlZoom(_ value: Double) {
        cancelSnap()
        selection = nil
        applyZoom(value, anchor: controlAnchor ?? makeAnchor(at: center), screenPoint: center)
    }

    func showDetails(at point: CGPoint, preservingSelectionOnMiss: Bool = false) {
        let layoutPoint = CGPoint(x: point.x - scene.translation.x, y: point.y - scene.translation.y)
        let target = scene.layout.hitTest(layoutPoint, includingDayBackground: false)
        if target == nil && preservingSelectionOnMiss { return }
        detailPoint = point
        selection = target
    }

    func dismissDetails() { selection = nil }

    func stop() {
        pinchAnchor = nil
        controlAnchor = nil
        cancelSnap()
    }

    private var center: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }

    // MARK: Checkpoints and settle animation

    private var checkpoints: [Double] {
        [minimumZoom] + AZLayout.checkpointZooms.filter { $0 > minimumZoom + 0.01 }
    }

    private func nearestCheckpoint(to zoom: Double) -> Double {
        checkpoints.min { abs($0 - zoom) < abs($1 - zoom) } ?? zoom
    }

    private func settle(to target: Double, anchor: AZAnchor, screenPoint: CGPoint,
                        finalScreenPoint: CGPoint? = nil) {
        let finalPoint = finalScreenPoint ?? screenPoint
        guard abs(target - scene.zoom) > 0.001 else {
            cancelSnap()
            applyZoom(target, anchor: anchor, screenPoint: finalPoint)
            return
        }
        snap = AZSnap(target: target, startZoom: scene.zoom, anchor: anchor,
                      fromPoint: screenPoint, toPoint: finalPoint)
        guard displayLink == nil else { return }
        let proxy = AZDisplayLinkProxy { [weak self] link in self?.stepSnap(link) }
        let link = CADisplayLink(target: proxy, selector: #selector(AZDisplayLinkProxy.step(_:)))
        lastFrameTime = CACurrentMediaTime()
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stepSnap(_ link: CADisplayLink) {
        guard let snap else { cancelSnap(); return }
        let now = link.targetTimestamp
        let dt = max(0, min(0.05, now - lastFrameTime))
        lastFrameTime = now
        // Critically damped approach: fast right after release, gentle at the end.
        let zoom = scene.zoom + (snap.target - scene.zoom) * (1 - exp(-dt * 14))
        if abs(snap.target - zoom) < 0.003 {
            applyZoom(snap.target, anchor: snap.anchor, screenPoint: snap.toPoint)
            cancelSnap()
        } else {
            applyZoom(zoom, anchor: snap.anchor, screenPoint: snap.screenPoint(at: zoom))
        }
    }

    private func cancelSnap() {
        snap = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    private func makeAnchor(at screenPoint: CGPoint) -> AZAnchor {
        let point = CGPoint(x: screenPoint.x - scene.translation.x, y: screenPoint.y - scene.translation.y)
        let selected: AZSelection
        if let hit = scene.layout.hitTest(point) {
            selected = hit
        } else {
            // A pinch can start in a gutter or outside the calendar.
            let nearest = scene.layout.days.indices.min { lhs, rhs in
                azDistanceSquared(point, scene.layout.days[lhs].frame) <
                    azDistanceSquared(point, scene.layout.days[rhs].frame)
            } ?? 0
            selected = AZSelection(day: nearest, event: nil)
        }
        let rect = scene.layout.frame(for: selected)
        return AZAnchor(
            selection: selected,
            // Deliberately not clamped: otherwise a gutter pinch jumps to a tile edge.
            unitPoint: CGPoint(x: (point.x - rect.minX) / rect.width,
                               y: (point.y - rect.minY) / rect.height)
        )
    }

    private func applyZoom(_ value: Double, anchor: AZAnchor, screenPoint: CGPoint) {
        let zoom = min(AZLayout.maximumZoom, max(minimumZoom, value))
        let layout = AZLayout(data: days, zoom: zoom)
        let target = anchor.point(in: layout)
        // Layout already includes scale. Do not multiply target by zoom again.
        // No implicit animation or offset clamp while tracking a finger.
        scene = AZScene(
            zoom: zoom,
            translation: CGPoint(x: screenPoint.x - target.x, y: screenPoint.y - target.y),
            layout: layout
        )
    }
}

// MARK: - UIKit recognizers: pinch fixed at its start centroid + arbitration with one-finger pan

@MainActor
private struct AZGestureSurface: UIViewRepresentable {
    let model: AZModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let coordinator = context.coordinator
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 2
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.4
        hold.allowableMovement = 10
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: hold)
        tap.require(toFail: doubleTap)
        for recognizer in [pinch, pan, hold, tap, doubleTap] as [UIGestureRecognizer] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        coordinator.pinchRecognizer = pinch
        coordinator.panRecognizer = pan
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.model = model
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var model: AZModel
        weak var pinchRecognizer: UIPinchGestureRecognizer?
        weak var panRecognizer: UIPanGestureRecognizer?
        private var previousPanTouchCount = 0

        init(model: AZModel) { self.model = model }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                panRecognizer?.setTranslation(.zero, in: recognizer.view)
                model.beginPinch(at: recognizer.location(in: recognizer.view))
                // UIKit may report a small initial scale != 1; establish a clean baseline.
                recognizer.scale = 1
            case .changed:
                if recognizer.numberOfTouches >= 2 {
                    model.updatePinch(scale: recognizer.scale)
                }
            case .ended, .cancelled, .failed:
                // Do not re-anchor to location(in:) here: one finger may already have lifted.
                panRecognizer?.setTranslation(.zero, in: recognizer.view)
                previousPanTouchCount = 0
                // velocity is d(scale)/dt; convert to zoom levels: d(log2 scale)/dt.
                let scale = recognizer.scale
                let zoomVelocity = recognizer.state == .ended && scale > 0
                    ? Double(recognizer.velocity / scale) / log(2) : 0
                model.endPinch(zoomVelocity: zoomVelocity)
            default: break
            }
        }

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            let delta = recognizer.translation(in: recognizer.view)
            let touchCount = recognizer.numberOfTouches
            defer {
                recognizer.setTranslation(.zero, in: recognizer.view)
                previousPanTouchCount = touchCount
            }
            let pinchState = pinchRecognizer?.state
            guard !model.isPinching, pinchState != .began, pinchState != .changed else { return }
            // Two-finger translation is ignored: a pinch only zooms. Rebase when
            // returning to one finger, instead of applying a changed centroid as pan.
            guard touchCount == 1 else { return }
            guard previousPanTouchCount == 1 || recognizer.state == .began else { return }
            if recognizer.state == .began || recognizer.state == .changed {
                model.pan(by: delta)
            }
        }

        @objc func hold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                model.showDetails(at: recognizer.location(in: recognizer.view))
                if model.selection != nil { UISelectionFeedbackGenerator().selectionChanged() }
            case .changed:
                model.showDetails(at: recognizer.location(in: recognizer.view), preservingSelectionOnMiss: true)
            case .cancelled, .failed:
                model.dismissDetails()
            default: break // Keep the detail card open after the finger lifts.
            }
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended { model.dismissDetails() }
        }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended { model.zoomOneLevel(at: recognizer.location(in: recognizer.view)) }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Only pinch + pan may coexist. Pinch owns translation while active.
            (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
        }
    }
}

// MARK: - Renderer; paint and hit-testing use the same layout snapshot

private enum AZPainter {
    static func draw(
        context: inout GraphicsContext, size: CGSize, scene: AZScene,
        days: [AZDay], selection: AZSelection?
    ) {
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2)
        let offset = scene.translation
        let reveal = scene.layout.reveal
        for i in days.indices {
            let geometry = scene.layout.days[i]
            let rect = geometry.frame.offsetBy(dx: offset.x, dy: offset.y)
            guard rect.intersects(viewport) else { continue }
            let day = days[i]
            let radius = min(10, max(1.5, scene.layout.side * 0.09))
            let path = Path(roundedRect: rect, cornerRadius: radius)
            context.fill(path, with: .color(Color(.secondarySystemBackground)))
            context.fill(path, with: .color(heatColor(day.events.count).opacity(Double(1 - reveal))))
            if day.isToday {
                context.stroke(path, with: .color(.accentColor), lineWidth: 1)
            } else {
                context.stroke(path, with: .color(.primary.opacity(Double(0.08 + 0.07 * reveal))), lineWidth: 0.7)
            }

            if reveal > 0 {
                var dayContext = context
                dayContext.clip(to: path)
                let labelOpacity = azSmooth(0.35, 0.9, reveal)
                var labelContext = dayContext
                labelContext.opacity = Double(labelOpacity)
                drawText(day.shortDate, in: CGRect(x: rect.minX + 9, y: rect.minY + 7,
                                                   width: rect.width - 18, height: 15),
                         fontSize: 11, color: .primary.opacity(0.8), context: &labelContext)
                if day.events.isEmpty {
                    labelContext.draw(Text("No saved events").font(.system(size: 12)).foregroundColor(.gray),
                                      at: CGPoint(x: rect.midX, y: rect.midY))
                }

                for j in day.events.indices {
                    let eventRect = geometry.events[j].offsetBy(dx: offset.x, dy: offset.y)
                    guard eventRect.intersects(viewport) else { continue }
                    drawEvent(day.events[j], rect: eventRect, opacity: reveal, context: &dayContext)
                }
            }
        }

        drawCalendarLabels(context: &context, scene: scene, days: days, viewport: viewport)
        if let selection {
            let rect = scene.layout.frame(for: selection).offsetBy(dx: offset.x, dy: offset.y)
            context.stroke(Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: 6),
                           with: .color(.primary), lineWidth: 2)
        }
    }

    private static func drawEvent(_ event: AZEvent, rect: CGRect, opacity: CGFloat, context: inout GraphicsContext) {
        var context = context
        context.opacity = Double(opacity)
        let textProgress = azSmooth(56, 105, rect.width)
        let path = Path(roundedRect: rect, cornerRadius: min(8, rect.width * 0.12))
        context.fill(path, with: .color(event.kind.color.opacity(Double(azMix(0.90, 0.14, textProgress)))))
        context.stroke(path, with: .color(event.kind.color.opacity(0.55)), lineWidth: 0.8)
        context.clip(to: path)

        var glyphContext = context
        glyphContext.opacity *= Double(azSmooth(13, 24, rect.width) * (1 - textProgress))
        glyphContext.draw(
            Text(event.kind.glyph).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.primary),
            at: CGPoint(x: rect.midX, y: rect.midY)
        )

        var textContext = context
        textContext.opacity *= Double(textProgress)
        drawText(event.reference, in: CGRect(x: rect.minX + 8, y: rect.minY + 8,
                                            width: rect.width - 16, height: 15),
                 fontSize: 11, color: event.kind.color, context: &textContext)
        drawText(event.title, in: CGRect(x: rect.minX + 8, y: rect.minY + 29,
                                        width: rect.width - 16, height: min(50, rect.height - 33)),
                 fontSize: 12, color: .primary.opacity(0.9), context: &textContext)

        var metadataContext = context
        metadataContext.opacity *= Double(azSmooth(125, 180, rect.width))
        drawText(event.author.isEmpty ? event.time : "@\(event.author) · \(event.time)",
                 in: CGRect(x: rect.minX + 8, y: rect.maxY - 40, width: rect.width - 16, height: 14),
                 fontSize: 10, color: .gray, context: &metadataContext)
        drawText(event.statistics,
                 in: CGRect(x: rect.minX + 8, y: rect.maxY - 23, width: rect.width - 16, height: 14),
                 fontSize: 9, color: event.kind.color, context: &metadataContext)
    }

    private static func drawCalendarLabels(
        context: inout GraphicsContext, scene: AZScene, days: [AZDay], viewport: CGRect
    ) {
        let symbols = Calendar.current.shortWeekdaySymbols
        let weekdays = Array(symbols.dropFirst()) + [symbols[0]]
        let translation = scene.translation
        for row in [0, 2, 4, 6] {
            let frame = scene.layout.days[row].frame
            let y = frame.minY + min(frame.height / 2, 14) + translation.y
            guard y > 0, y < viewport.height else { continue }
            context.draw(Text(weekdays[row]).font(.system(size: 9)).foregroundColor(.gray),
                         at: CGPoint(x: 16 + translation.x, y: y))
        }
        var previousMonth = ""
        var previousLabelX = -CGFloat.infinity
        for week in 0..<(days.count / 7) {
            let index = week * 7
            let month = days[index].month
            guard month != previousMonth else { continue }
            previousMonth = month
            let frame = scene.layout.days[index].frame
            let x = frame.minX + translation.x
            if week + 1 < days.count / 7 {
                let nextIndex = (week + 1) * 7
                let nextFrame = scene.layout.days[nextIndex].frame
                if days[nextIndex].month != month && nextFrame.minX - frame.minX < 32 { continue }
            }
            guard x - previousLabelX >= 32 else { continue }
            previousLabelX = x
            context.draw(Text(month).font(.system(size: 10)).foregroundColor(.gray),
                         at: CGPoint(x: x, y: frame.minY - 15 + translation.y),
                         anchor: .leading)
        }
    }

    private static func drawText(
        _ text: String, in rect: CGRect, fontSize: CGFloat,
        color: Color, context: inout GraphicsContext
    ) {
        guard rect.width > 0, rect.height > 0, context.opacity > 0.001 else { return }
        var clipped = context
        clipped.clip(to: Path(rect))
        clipped.draw(Text(text).font(.system(size: fontSize, weight: .medium)).foregroundColor(color), in: rect)
    }

    private static func heatColor(_ count: Int) -> Color {
        guard let opacity = ActivityHeatScale.greenOpacity(for: count) else {
            return Color(.tertiarySystemFill)
        }
        return .green.opacity(opacity)
    }
}

// MARK: - Math helpers

private func azClamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
    min(high, max(low, value))
}

private func azSmooth(_ low: CGFloat, _ high: CGFloat, _ value: CGFloat) -> CGFloat {
    let t = azClamp((value - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)
}

private func azMix(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat {
    from + (to - from) * progress
}

private func azMix(_ from: CGRect, _ to: CGRect, _ progress: CGFloat) -> CGRect {
    CGRect(x: azMix(from.minX, to.minX, progress), y: azMix(from.minY, to.minY, progress),
           width: azMix(from.width, to.width, progress), height: azMix(from.height, to.height, progress))
}

private func azDistanceSquared(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
    let dx = point.x - azClamp(point.x, rect.minX, rect.maxX)
    let dy = point.y - azClamp(point.y, rect.minY, rect.maxY)
    return dx * dx + dy * dy
}
