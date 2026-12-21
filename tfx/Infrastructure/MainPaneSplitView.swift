#if os(macOS)
import AppKit
import SwiftUI

/// Diagnostic log for `MainPaneSplitView` only. Enabled by
/// `TFX_PANE_LAYOUT_LOGS=1` in the environment OR by toggling
/// `Developer.showsPaneLayoutLogs` in portable UI state. Off by default
/// so production logs aren't noisy; turn on while debugging
/// pane / window-size behavior.
///
/// The `@autoclosure` wrapper skips the message's string
/// interpolation entirely when the log is disabled — important
/// because this is called from layout / persist hot paths where
/// the interpolation cost (formatting frames, doubles, etc.) is
/// non-trivial even when nobody is watching.
@inlinable
func paneLog(_ message: @autoclosure () -> String) {
    guard isPaneLogEnabled else { return }
    print("[tfx pane] \(message())")
}

@usableFromInline
let isPaneLogEnabled: Bool = {
    ProcessInfo.processInfo.environment["TFX_PANE_LAYOUT_LOGS"] == "1"
        || PortablePreferences.shared.bool(forKey: "Developer.showsPaneLayoutLogs")
}()

/// Resolver-owned three-pane layout with explicit draggable separators.
struct MainPaneSplitView: NSViewRepresentable {
    /// SwiftUI content for the folder tree pane.
    let folderContent: AnyView
    /// SwiftUI content for the central file area (always present).
    let fileAreaContent: AnyView
    /// SwiftUI content for the preview pane.
    let previewContent: AnyView

    /// Which side panes should currently be shown. Hidden panes are
    /// assigned zero width by the resolver, which also hides their divider.
    let isFolderVisible: Bool
    let isPreviewVisible: Bool

    /// Stored widths the side panes should restore to when visible.
    /// Two-way binding so user-drag results can be persisted back.
    @Binding var folderWidth: Double
    @Binding var previewWidth: Double

    /// Whether the file area's own internal split is active. Drives
    /// the file-area minimum width that this wrapper enforces (and
    /// passes through to the window's `contentMinSize`).
    let isSplitViewVisible: Bool

    /// Minimum width the file area must keep, used by the split
    /// container's layout. Depends on
    /// whether the file area's own internal split is active.
    let fileAreaMinimumWidth: CGFloat

    /// Smallest window content height — propagated to the window's
    /// `contentMinSize` alongside the computed minimum width.
    let minimumWindowHeight: CGFloat

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> MainPaneContainer {
        let container = MainPaneContainer()
        context.coordinator.install(in: container)
        DispatchQueue.main.async {
            context.coordinator.applyContentMinSize()
            context.coordinator.applyResolvedFrames(in: container)
        }
        return container
    }

    func updateNSView(_ nsView: MainPaneContainer, context: Context) {
        paneLog("updateNSView: folder=\(isFolderVisible) preview=\(isPreviewVisible)/\(previewWidth) split=\(isSplitViewVisible) fileAreaMin=\(fileAreaMinimumWidth)")
        context.coordinator.parent = self
        // Refresh SwiftUI content inside each hosted subview so
        // upstream state changes (active pane highlight, file
        // list updates, etc.) propagate through.
        context.coordinator.updateHost(context.coordinator.folderHost, with: folderContent)
        context.coordinator.updateHost(context.coordinator.fileAreaHost, with: fileAreaContent)
        context.coordinator.updateHost(context.coordinator.previewHost, with: previewContent)

        // Root replacement can trigger AppKit layout immediately. Restore
        // resolver-owned frames in this update, before they can be displayed.
        context.coordinator.applyResolvedFrames(in: nsView)

        DispatchQueue.main.async {
            // Keep window minimum updates outside SwiftUI's update pass.
            context.coordinator.applyContentMinSize()
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject {
        var parent: MainPaneSplitView
        weak var splitView: MainPaneContainer?
        var folderHost: NSHostingView<AnyView>!
        var fileAreaHost: NSHostingView<AnyView>!
        var previewHost: NSHostingView<AnyView>!

        /// Content refreshes and resolver writes can also emit resize
        /// notifications. Those frames are layout output, not divider input.
        private var isApplyingResolvedFrames = false

        /// The header-driven minimum content width that SwiftUI
        /// propagates into `NSWindow.contentMinSize` from the view
        /// tree (the search field + toolbar row can't render below a
        /// certain width). `applyContentMinSize` must never push the
        /// window floor below this — doing so lets the user drag the
        /// window narrower than the header needs, at which point the
        /// header (and the pane container it shares the column with)
        /// overflows the window and gets centered + clipped, pushing
        /// the width-stable folder pane off the left edge. Captured
        /// from SwiftUI's own writes (see `applyContentMinSize`),
        /// never hard-coded, so it tracks localization / font changes.
        private var headerDrivenMinWidth: CGFloat = 0

        /// Last width we wrote to `contentMinSize` ourselves. Used to
        /// tell our own writes apart from SwiftUI's: when the live
        /// value differs from this, SwiftUI re-derived it from the
        /// view tree, so it is an authoritative header-driven floor.
        private var lastWrittenMinWidth: CGFloat = -1

        /// Preview width produced by window resizing. This is a
        /// continuity value for the current session layout, not a
        /// preference: direct preview-divider drags still write
        /// `parent.previewWidth`, while window resize only updates
        /// this transient display width.
        private var displayedPreviewWidth: Double?

        /// Last split-view width we laid out. Used to route window
        /// width deltas into the preview pane while it is visible.
        private var lastAppliedTotalWidth: CGFloat?

        init(parent: MainPaneSplitView) {
            self.parent = parent
        }

        private var draggedFolderWidth: Double?
        private var draggedPreviewWidth: Double?

        func install(in container: MainPaneContainer) {
            splitView = container
            container.coordinator = self
            folderHost = makeHost(for: parent.folderContent)
            fileAreaHost = makeHost(for: parent.fileAreaContent)
            previewHost = makeHost(for: parent.previewContent)
            container.addSubview(folderHost)
            container.addSubview(fileAreaHost)
            container.addSubview(previewHost)
            container.addSubview(container.folderDivider)
            container.addSubview(container.previewDivider)
            applyResolvedFrames(in: container)
        }

        // MARK: View hosting

        func makeHost(for content: AnyView) -> NSHostingView<AnyView> {
            let host = NSHostingView(rootView: content)
            host.translatesAutoresizingMaskIntoConstraints = true
            // The resolver owns pane widths, so hosted content must not
            // publish intrinsic size constraints back to the split view.
            host.sizingOptions = []
            // CRUCIAL: NSHostingView does NOT clip its content to the
            // host's frame by default. When SwiftUI lays out content
            // with an intrinsic width wider than the frame
            // the resolver gave us (e.g. folder tree natural width
            // > stored 250pt forced into a 181pt frame during a
            // narrow-window live resize), the SwiftUI content
            // overflows and visually draws on top of the neighbor
            // pane. Enable layer-backed clipping so the host
            // physically cannot paint outside its frame.
            host.wantsLayer = true
            host.layer?.masksToBounds = true
            return host
        }

        func updateHost(_ host: NSHostingView<AnyView>?, with content: AnyView) {
            host?.rootView = content
        }

        // MARK: Window-level state (single owner of contentMinSize)

        /// Write the window's `contentMinSize` from hard minimums
        /// for the current pane state. Stored pane widths are user
        /// preferences for normal allocation; they do not raise the
        /// window floor.
        func applyContentMinSize() {
            guard let window = splitView?.window else {
                paneLog("applyContentMinSize: no window yet, skipping")
                return
            }
            let divider = splitView?.dividerThickness ?? 1
            var width = parent.fileAreaMinimumWidth
            var components = "fileArea=\(parent.fileAreaMinimumWidth)"
            if parent.isFolderVisible {
                let folderWidth = LayoutPane.folderTree.minimumWidth
                width += folderWidth + divider
                components += " folderMin=\(folderWidth)+\(divider)"
            }
            if parent.isPreviewVisible {
                let previewWidth = LayoutPane.preview.minimumWidth
                width += previewWidth + divider
                components += " previewMin=\(previewWidth)+\(divider)"
            }
            // `width` so far is the pane-driven floor (folder + file
            // area + preview + dividers). But the window also has to
            // fit the HEADER above the split, whose minimum width is
            // larger than a single narrow pane configuration. SwiftUI
            // derives that header minimum and writes it into
            // `contentMinSize`; if the live value differs from what we
            // last wrote, SwiftUI just re-derived it, so capture it as
            // the authoritative header-driven floor. Distinguishing
            // SwiftUI's writes from our own this way avoids mistaking a
            // stale *pane*-driven value (e.g. the wider preview-shown
            // floor, left behind after the preview was hidden) for the
            // header minimum.
            let liveMinWidth = window.contentMinSize.width
            if liveMinWidth != lastWrittenMinWidth {
                headerDrivenMinWidth = liveMinWidth
            }
            let finalWidth = max(width, headerDrivenMinWidth)
            let newMinSize = NSSize(width: finalWidth, height: parent.minimumWindowHeight)
            let oldMinSize = window.contentMinSize
            paneLog("applyContentMinSize: \(components) → paneMin=\(width) header=\(headerDrivenMinWidth) final=\(finalWidth)x\(parent.minimumWindowHeight); old=\(oldMinSize.width)x\(oldMinSize.height); windowFrame=\(window.frame.width)")
            if window.contentMinSize != newMinSize {
                window.contentMinSize = newMinSize
                paneLog("  wrote contentMinSize")
            }
            lastWrittenMinWidth = finalWidth
        }

        func applyResolvedFrames(in splitView: MainPaneContainer) {
            guard !isApplyingResolvedFrames else { return }
            isApplyingResolvedFrames = true
            defer { isApplyingResolvedFrames = false }
            guard let folder = folderHost,
                  let fileArea = fileAreaHost,
                  let preview = previewHost else { return }
            let totalWidth = splitView.bounds.width
            let totalHeight = splitView.bounds.height
            guard totalWidth > 0, totalHeight > 0 else {
                paneLog("applyResolvedFrames: skip zero bounds \(totalWidth)x\(totalHeight)")
                return
            }
            paneLog("applyResolvedFrames: total=\(totalWidth) folderVisible=\(parent.isFolderVisible) previewVisible=\(parent.isPreviewVisible)")
            let divider = splitView.dividerThickness

            let folderVisible = parent.isFolderVisible
            let previewVisible = parent.isPreviewVisible

            let windowLive = splitView.window?.inLiveResize ?? false
            if !previewVisible {
                displayedPreviewWidth = nil
            }
            let preferredFolderWidth = draggedFolderWidth ?? parent.folderWidth
            let preferredPreviewWidth: Double?
            if let draggedPreviewWidth {
                preferredPreviewWidth = draggedPreviewWidth
            } else if previewVisible,
                      windowLive,
                      let lastAppliedTotalWidth {
                let basePreviewWidth = displayedPreviewWidth
                    ?? (preview.frame.width >= LayoutPane.preview.minimumWidth
                        ? Double(preview.frame.width)
                        : parent.previewWidth)
                preferredPreviewWidth = basePreviewWidth + Double(totalWidth - lastAppliedTotalWidth)
            } else {
                preferredPreviewWidth = displayedPreviewWidth
            }

            let layout = PaneLayoutResolver.mainPanes(
                totalWidth: totalWidth,
                dividerWidth: divider,
                isFolderVisible: folderVisible,
                isPreviewVisible: previewVisible,
                isSplitViewVisible: parent.isSplitViewVisible,
                storedFolderWidth: preferredFolderWidth,
                storedPreviewWidth: parent.previewWidth,
                displayedPreviewWidth: preferredPreviewWidth
            )

            var dividersShown: CGFloat = 0
            if folderVisible { dividersShown += divider }
            if previewVisible { dividersShown += divider }

            let folderWidth = layout.folderWidth
            let previewWidth = layout.previewWidth
            let fileAreaWidth = layout.fileAreaWidth

            var x: CGFloat = 0
            let folderFrame = NSRect(x: x, y: 0, width: folderWidth, height: totalHeight)
            if folder.frame != folderFrame { folder.frame = folderFrame }
            if folderVisible { x += folderWidth + divider }
            let fileAreaFrame = NSRect(x: x, y: 0, width: fileAreaWidth, height: totalHeight)
            if fileArea.frame != fileAreaFrame { fileArea.frame = fileAreaFrame }
            x += fileAreaWidth
            if previewVisible { x += divider }
            let previewFrame = NSRect(x: x, y: 0, width: previewWidth, height: totalHeight)
            if preview.frame != previewFrame { preview.frame = previewFrame }
            if previewVisible, windowLive {
                displayedPreviewWidth = Double(previewWidth)
            }
            splitView.placeDividers(
                folderX: folderFrame.maxX,
                previewX: previewFrame.minX - divider,
                folderVisible: folderVisible,
                previewVisible: previewVisible
            )
            lastAppliedTotalWidth = totalWidth
            paneLog("  frames folder=\(folderWidth) file=\(fileAreaWidth) preview=\(previewWidth) dividers=\(dividersShown)")
        }

        /// Drag input is a preference; the resolver remains the only frame writer.
        func dragDivider(for pane: LayoutPane, initialWidth: CGFloat, translation: CGFloat) {
            guard let splitView, translation.isFinite else { return }
            switch pane {
            case .folderTree where parent.isFolderVisible:
                draggedFolderWidth = Double(initialWidth + translation)
            case .preview where parent.isPreviewVisible:
                draggedPreviewWidth = Double(initialWidth - translation)
            default:
                return
            }
            applyResolvedFrames(in: splitView)
        }

        // A stored preference may already exceed the available space when
        // tracking begins. Compare with the visible width at mouse-down.
        func finishDividerDrag(for pane: LayoutPane, initialWidth: CGFloat) {
            defer {
                draggedFolderWidth = nil
                draggedPreviewWidth = nil
            }
            switch pane {
            case .folderTree where parent.isFolderVisible:
                guard let width = folderHost?.frame.width,
                      width >= LayoutPane.folderTree.minimumWidth,
                      abs(width - initialWidth) > 0.5 else { return }
                parent.folderWidth = Double(width)
            case .preview where parent.isPreviewVisible:
                guard let width = previewHost?.frame.width,
                      width >= LayoutPane.preview.minimumWidth,
                      abs(width - initialWidth) > 0.5 else { return }
                displayedPreviewWidth = Double(width)
                parent.previewWidth = Double(width)
            default:
                return
            }
        }
    }
}

/// Plain AppKit container: resizing never invokes native split-view allocation.
final class MainPaneContainer: NSView {
    weak var coordinator: MainPaneSplitView.Coordinator?
    let dividerThickness: CGFloat = 1
    let folderDivider = MainPaneDivider(pane: .folderTree)
    let previewDivider = MainPaneDivider(pane: .preview)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        coordinator?.applyResolvedFrames(in: self)
    }

    override func layout() {
        super.layout()
        coordinator?.applyResolvedFrames(in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.applyContentMinSize()
        coordinator?.applyResolvedFrames(in: self)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        coordinator?.applyResolvedFrames(in: self)
    }

    func placeDividers(folderX: CGFloat, previewX: CGFloat, folderVisible: Bool, previewVisible: Bool) {
        for (handle, x, visible) in [
            (folderDivider, folderX, folderVisible),
            (previewDivider, previewX, previewVisible)
        ] {
            if handle.isHidden == visible { handle.isHidden = !visible }
            // Keep the painted point aligned to the pane edge at 1x and 2x.
            let frame = NSRect(x: x - 4, y: 0, width: 9, height: bounds.height)
            if handle.frame != frame { handle.frame = frame }
        }
    }
}

final class MainPaneDivider: NSView {
    let pane: LayoutPane
    private var initialWindowX: CGFloat?
    private var initialWidth: CGFloat = 0
    private var didDrag = false

    init(pane: LayoutPane) {
        self.pane = pane
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let container = superview as? MainPaneContainer,
              let coordinator = container.coordinator else { return }
        initialWindowX = event.locationInWindow.x
        switch pane {
        case .folderTree: initialWidth = coordinator.folderHost.frame.width
        case .preview: initialWidth = coordinator.previewHost.frame.width
        }
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let initialWindowX,
              let container = superview as? MainPaneContainer else { return }
        let translation = event.locationInWindow.x - initialWindowX
        guard abs(translation) > 0.5 || didDrag else { return }
        didDrag = true
        container.coordinator?.dragDivider(for: pane, initialWidth: initialWidth, translation: translation)
    }

    override func mouseUp(with event: NSEvent) {
        defer { initialWindowX = nil; didDrag = false }
        guard didDrag, let container = superview as? MainPaneContainer else { return }
        if let initialWindowX {
            container.coordinator?.dragDivider(
                for: pane, initialWidth: initialWidth,
                translation: event.locationInWindow.x - initialWindowX
            )
        }
        container.coordinator?.finishDividerDrag(for: pane, initialWidth: initialWidth)
    }
}
#endif
