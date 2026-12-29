#if os(macOS)
import AppKit
import SwiftUI

@MainActor
enum EditorSessionRegistry {
    static let sessions = NSHashTable<VimEditorSession>.weakObjects()
    static func closeAll() -> Bool {
        for session in sessions.allObjects where session.document != nil {
            guard session.close() else { return false }
        }
        return true
    }
}

struct EditorWindowGuard: NSViewRepresentable {
    let session: VimEditorSession
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.install(view.window) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { context.coordinator.install(view.window) }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if coordinator.window?.delegate === coordinator { coordinator.window?.delegate = coordinator.previous }
    }
    final class Coordinator: NSObject, NSWindowDelegate {
        let session: VimEditorSession
        weak var previous: NSWindowDelegate?
        weak var window: NSWindow?
        init(session: VimEditorSession) { self.session = session }
        func install(_ window: NSWindow?) {
            guard let window, window.delegate !== self else { return }
            self.window = window
            previous = window.delegate
            window.delegate = self
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard session.close() else { return false }
            return previous?.windowShouldClose?(sender) ?? true
        }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (previous?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            previous?.responds(to: selector) == true ? previous : super.forwardingTarget(for: selector)
        }
    }
}
#endif

#if os(macOS)
/// Intercept pointer navigation before the destination control changes selection or focus.
struct EditorPointerGuard: NSViewRepresentable {
    let session: VimEditorSession
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak coordinator = context.coordinator] event in
            guard let coordinator, let view = coordinator.view,
                  event.window === view.window, coordinator.session.document != nil else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            guard !view.bounds.contains(location) else { return event }
            return coordinator.session.close() ? event : nil
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
    final class Coordinator {
        let session: VimEditorSession
        weak var view: NSView?
        var monitor: Any?
        init(session: VimEditorSession) { self.session = session }
    }
}
#endif
