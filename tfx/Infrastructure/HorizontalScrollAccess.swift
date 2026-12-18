#if os(macOS)
import AppKit
import SwiftUI

/// Bridges a SwiftUI `ScrollView` to its underlying `NSScrollView` and
/// registers a horizontal scroll closure on the supplied `FileBrowserModel`.
///
/// The closure clamps to the document bounds, so calling it from the
/// keyboard handler simply nudges the view by the requested delta without
/// over-scrolling. Embed this view inside the scroll content (typically as
/// a `.background`) so `enclosingScrollView` resolves to the correct
/// `NSScrollView`.
struct HorizontalScrollAccess: NSViewRepresentable {
    let model: FileBrowserModel

    func makeNSView(context: Context) -> HorizontalScrollAccessView {
        HorizontalScrollAccessView(model: model)
    }

    func updateNSView(_ nsView: HorizontalScrollAccessView, context: Context) {
        nsView.model = model
        nsView.refreshHandler()
    }

    static func dismantleNSView(_ nsView: HorizontalScrollAccessView, coordinator: ()) {
        nsView.clearHandler()
        nsView.stopMonitoringScrollWheel()
    }
}

final class HorizontalScrollAccessView: NSView {
    weak var model: FileBrowserModel?
    private var scrollWheelMonitor: Any?

    init(model: FileBrowserModel) {
        self.model = model
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refreshHandler()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoringScrollWheel()
        guard window != nil else { return }
        // The file list has a nested vertical scroll view. Intercept Shift
        // wheel events before that view can consume them.
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.handleShiftScroll(event) else { return event }
            return nil
        }
    }

    func stopMonitoringScrollWheel() {
        if let scrollWheelMonitor {
            NSEvent.removeMonitor(scrollWheelMonitor)
            self.scrollWheelMonitor = nil
        }
    }

    private func handleShiftScroll(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.shift),
              let window, event.window === window,
              let scrollView = enclosingScrollView,
              let documentView = scrollView.documentView else { return false }

        let clipView = scrollView.contentView
        let location = clipView.convert(event.locationInWindow, from: nil)
        guard clipView.visibleRect.contains(location),
              documentView.bounds.width > scrollView.documentVisibleRect.width else { return false }

        // AppKit may already transpose a Shift-wheel event to the X axis.
        let delta = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta != 0 else { return false }
        let scale = event.hasPreciseScrollingDeltas ? 1 : scrollView.horizontalLineScroll
        Self.scroll(scrollView, by: -delta * scale)
        return true
    }

    func refreshHandler() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let scrollView = self.enclosingScrollView else {
                self.model?.horizontalScrollHandler = nil
                return
            }
            self.model?.horizontalScrollHandler = { [weak scrollView] delta in
                guard let scrollView else { return }
                Self.scroll(scrollView, by: delta)
            }
        }
    }

    func clearHandler() {
        model?.horizontalScrollHandler = nil
    }

    private static func scroll(_ scrollView: NSScrollView, by delta: CGFloat) {
        guard let documentView = scrollView.documentView else { return }
        let visible = scrollView.documentVisibleRect
        let maxX = max(0, documentView.bounds.width - visible.width)
        let nextX = max(0, min(maxX, visible.origin.x + delta))
        let nextOrigin = NSPoint(x: nextX, y: visible.origin.y)
        scrollView.contentView.scroll(to: nextOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

#endif
