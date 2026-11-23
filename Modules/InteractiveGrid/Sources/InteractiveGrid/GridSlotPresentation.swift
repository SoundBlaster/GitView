import SwiftUI

public extension EnvironmentValues {
    /// Visibility of foreground content when a slot changes which item it presents.
    @Entry var gridSlotContentOpacity: Double = 1
}

@MainActor @Observable final class GridSlotProgress {
    var value: CGFloat = 0
    var translation = CGSize.zero
}

struct GridSlotPresentation<Cell: View, Header: View>: View {
    let transition: GridSlotTransition
    let progress: GridSlotProgress
    let sourceColumns: Int
    let targetColumns: Int
    let sourceOffset: CGFloat
    let targetOffset: CGFloat
    let headerHeight: CGFloat
    let header: Header
    let cell: (Int, Int) -> Cell

    var body: some View {
        let fraction = progress.value
        let translation = progress.translation
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                header
                    .padding(.horizontal, GridSlotLayout.horizontalInset)
                    .frame(width: geometry.size.width, height: headerHeight, alignment: .topLeading)
                    .offset(y: -sourceOffset + (sourceOffset - targetOffset) * fraction + translation.height)
                ForEach(transition.contents) { slot in
                    let frame = slot.frame(progress: fraction)
                    ZStack {
                        if let source = slot.source {
                            let opacity = slot.source == slot.destination ? CGFloat(1) : 1 - fraction
                            card(source, columns: sourceColumns, opacity: opacity, replacing: slot.destination != nil)
                        }
                        if let destination = slot.destination, destination != slot.source {
                            card(destination, columns: targetColumns, opacity: fraction, replacing: slot.source != nil)
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    .offset(x: frame.minX + translation.width, y: frame.minY + translation.height)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func card(_ index: Int, columns: Int, opacity: CGFloat, replacing: Bool) -> some View {
        let foreground = replacing ? GridSlotContentFade.foregroundMultiplier(layerOpacity: opacity) : 1
        return cell(index, columns)
            .environment(\.gridSlotContentOpacity, Double(foreground))
            .opacity(Double(opacity))
    }

}
