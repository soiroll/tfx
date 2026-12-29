#if os(macOS)
import AppKit
import SwiftUI

struct FileRowInteractionOverlay: NSViewRepresentable {
    let item: FileItem
    let model: FileBrowserModel
    let activate: () -> Void

    func makeNSView(context: Context) -> FileRowInteractionView {
        FileRowInteractionView(item: item, model: model, activate: activate)
    }

    func updateNSView(_ nsView: FileRowInteractionView, context: Context) {
        nsView.item = item
        nsView.model = model
        nsView.activate = activate
    }
}

final class FileRowInteractionView: NSView, NSDraggingSource {
    var item: FileItem
    weak var model: FileBrowserModel?
    var activate: () -> Void
    private var mouseDownEvent: NSEvent?
    private var hasStartedDrag = false

    init(item: FileItem, model: FileBrowserModel, activate: @escaping () -> Void) {
        self.item = item
        self.model = model
        self.activate = activate
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        item = FileItem(url: URL(fileURLWithPath: "/"))
        activate = {}
        super.init(coder: coder)
    }

    override func mouseDown(with event: NSEvent) {
        guard model?.canLeaveEditor?() ?? true else { return }
        activate()
        mouseDownEvent = event
        hasStartedDrag = false

        if event.clickCount >= 2 {
            mouseDownEvent = nil
            model?.select(item)
            model?.open(item)
            return
        }

        model?.selectForMouseDown(item, modifiers: event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !hasStartedDrag, let mouseDownEvent, let model else { return }
        hasStartedDrag = true

        if mouseDownEvent.modifierFlags.contains(.command), !model.isSelected(item) {
            model.select(item, extending: true)
        }
        let dragItems = model.dragItemsForFileRow(item)
        guard !dragItems.isEmpty else { return }

        let dragStart = convert(mouseDownEvent.locationInWindow, from: nil)
        let draggingItems = dragItems.map { dragItem in
            let item = NSDraggingItem(pasteboardWriter: dragItem.url as NSURL)
            item.setDraggingFrame(
                NSRect(x: dragStart.x - 16, y: dragStart.y - 16, width: 32, height: 32),
                contents: FileIconCache.shared.icon(for: dragItem.url, cacheKey: dragItem.iconCacheKey, size: 32)
            )
            return item
        }
        let session = beginDraggingSession(with: draggingItems, event: mouseDownEvent, source: self)
        // Suppress the AppKit "snap back to source" animation. SwiftUI
        // drop targets that consume the drop (e.g. the pinned-folder
        // section, which records the drop as in-app state rather than a
        // file-system move) don't communicate "success" back to the
        // drag session in a way AppKit recognizes, so the default
        // bounce-back makes a successful pin look like a rejected drop.
        // Without the bounce, the drag image simply disappears at the
        // drop point on both success and reject, which reads
        // identically to Finder's modern drop behavior.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    override func mouseUp(with event: NSEvent) {
        guard !hasStartedDrag, let mouseDownEvent else { return }
        model?.selectForMouseUp(item, modifiers: mouseDownEvent.modifierFlags)
        self.mouseDownEvent = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard model?.canLeaveEditor?() ?? true else { return }
        // Activate the pane and update the selection so the SwiftUI
        // contextMenu opens with the right-clicked row reflected in the
        // visual selection and the menu actions operate on the expected
        // item. `selectForContextMenu` keeps the existing multi-selection if
        // the right-clicked row is part of it, otherwise it narrows the
        // selection to just this row.
        activate()
        model?.selectForContextMenu(item)
        nextResponder?.rightMouseDown(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // `animatesToStartingPositionsOnCancelOrFail = false`
        // alone does not always suppress the snap-back when the
        // drop is consumed by a SwiftUI `.onDrop` in a different
        // pane (cross-pane drag in split view) — AppKit still
        // thinks the drop "failed" because SwiftUI never calls
        // the AppKit-side `performDragOperation:` that would
        // mark success. Clearing the drag images at session end
        // makes there be nothing left to animate, which is what
        // Finder visually does on cross-pane move.
        session.enumerateDraggingItems(
            options: [],
            for: nil,
            classes: [NSURL.self],
            searchOptions: [:]
        ) { draggingItem, _, _ in
            draggingItem.imageComponentsProvider = { [] }
        }
    }
}
#endif
