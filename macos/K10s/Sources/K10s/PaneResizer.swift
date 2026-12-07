import AppKit
import SwiftUI

/// The 1 px neatline between two panes, with a 7 px drag area centred on it (ADR 0010).
/// Dragging sets `width` through `clamp`; a double-click puts it back to `reset`.
/// `grows` is +1 when dragging right widens the pane (sidebar), -1 when dragging left does (inspector).
struct PaneResizer: View {
    @Binding var width: Double
    var grows: CGFloat
    var reset: CGFloat
    var clamp: (CGFloat) -> CGFloat

    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle().fill(Hy.neatline).frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        guard inside != hovering else { return }
                        hovering = inside
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let from = start ?? clamp(CGFloat(width))
                                start = from
                                width = Double(clamp(from + grows * drag.translation.width))
                            }
                            .onEnded { _ in start = nil }
                    )
                    .onTapGesture(count: 2) { width = Double(reset) }
            }
            .zIndex(1)
    }
}
