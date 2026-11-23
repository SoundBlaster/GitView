import InteractiveGrid
import SwiftUI
import UIKit
import WorkDomain

struct TodayPage: View {
    let items: [DemoWork.Item]
    @State private var columns = 8
    @State private var width: CGFloat = 0
    @State private var selected: DemoWork.Item?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var effectiveColumns: Int { dynamicTypeSize.isAccessibilitySize ? min(columns, 2) : columns }

    var body: some View {
        InteractiveGridView(items: items, columns: Binding(get: { effectiveColumns }, set: { columns = $0 }),
            maximumColumns: dynamicTypeSize.isAccessibilitySize ? 2 : 8,
            header: Text("Demo data · GitHub is not connected").font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading),
            preview: preview
        ) { item, _ in
            Button { selected = item } label: {
                WorkCell(item: item)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("demo.work.\(item.id)")
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 32 } action: { width = $0 }
        .navigationTitle("Today · Demo")
        .toolbar {
            Menu("Zoom", systemImage: "plus.magnifyingglass") {
                Button("Larger", systemImage: "plus.magnifyingglass") { changeZoom(.larger) }
                Button("Smaller", systemImage: "minus.magnifyingglass") { changeZoom(.smaller) }
            }
        }
        .sheet(item: $selected) { item in
            NavigationStack {
                List {
                    LabeledContent("Demo pull request", value: "#\(item.id)")
                        .accessibilityIdentifier("demo.detail.number.\(item.id)")
                    LabeledContent("State", value: item.completed ? "Merged" : "Open")
                }.navigationTitle("Demo details")
            }
        }
    }

    private func preview(_ item: DemoWork.Item) -> GridCellPreview {
        GridCellPreview(content: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Demo pull request #\(item.id)").font(.headline)
                Label(item.completed ? "Merged" : "Open", systemImage: item.completed ? "checkmark" : "arrow.trianglehead.pull")
                    .foregroundStyle(.secondary)
            }
            .padding()
        }, actions: [UIAction(title: "View demo details", image: UIImage(systemName: "doc.text")) { _ in selected = item }],
           open: { selected = item })
    }

    private func changeZoom(_ direction: GridZoomDirection) {
        let next = GridDensity.next(current: effectiveColumns, direction: direction, width: Double(width), maxCellWidth: 320)
        columns = next
    }
}

private struct WorkCell: View {
    let item: DemoWork.Item
    @ScaledMetric(relativeTo: .caption) private var detailWidth: CGFloat = 115
    @Environment(\.gridSlotContentOpacity) private var contentOpacity

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(item.completed ? Color.green.opacity(0.25) : Color.blue.opacity(0.25))
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 320)
            .overlay {
                GeometryReader { geometry in
                    let threshold = min(220, detailWidth)
                    let reveal = min(1, max(0, (geometry.size.width - threshold * 0.75) / (threshold * 0.5)))
                    VStack {
                        Image(systemName: item.completed ? "checkmark" : "arrow.trianglehead.pull")
                        HStack(spacing: 3) {
                            Text("#\(String(item.id))")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.65)
                                .layoutPriority(1)
                            if reveal > 0 {
                                Text(item.completed ? "Merged" : "Open")
                                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                                    .opacity(reveal)
                            }
                        }
                        .padding(.horizontal, 3)
                    }
                    .foregroundStyle(item.completed ? .green : .blue)
                    .opacity(contentOpacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipped()
            }
            .accessibilityLabel("Demo pull request \(item.id), \(item.completed ? "merged" : "open")")
    }
}
