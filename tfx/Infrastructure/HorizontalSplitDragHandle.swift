#if os(macOS)
import SwiftUI

struct HorizontalSplitDragHandle: View {
    let onStarted: () -> Void
    let onChanged: (Double) -> Void
    let onEnded: (Double) -> Void

    @State private var isDragging = false
    @Environment(\.theme) private var theme

    var body: some View {
        Rectangle()
            .fill(isDragging ? theme.splitHandleActive : theme.splitHandleIdle)
            .frame(height: 1)
            .contentShape(Rectangle().inset(by: -4))
            .cursor(.resizeUpDown)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            onStarted()
                        }
                        onChanged(Double(value.translation.height))
                    }
                    .onEnded { value in
                        isDragging = false
                        onEnded(Double(value.translation.height))
                    }
            )
    }
}
#endif
