#if os(macOS)
import AppKit
import Combine
import SwiftUI

@MainActor
final class VimEditorSession: ObservableObject {
    enum Mode: String { case normal = "NORMAL", insert = "INSERT", visual = "VISUAL", visualLine = "VISUAL LINE" }
    @Published var document: EditorDocument?
    @Published var mode: Mode = .normal
    @Published var text = ""
    @Published var message = ""
    @Published var prompt: String?
    private(set) var editID = UUID()
    var paneID: BrowserPaneID?
    init() { EditorSessionRegistry.sessions.add(self) }
    weak var textView: VimTextView?
    weak var promptField: NSTextField?
    var submitPrompt: ((String) -> Void)?
    var didSave: (() -> Void)?
    private var isClosing = false
    var isDirty: Bool { document.map { $0.encoded(text) != $0.original } ?? false }

    func open(_ document: EditorDocument, pane: BrowserPaneID) {
        editID = UUID()
        text = document.text
        paneID = pane
        mode = .normal
        prompt = nil
        message = ""
        self.document = document
    }

    func owns(_ pane: BrowserPaneID) -> Bool {
        document != nil && paneID == pane
    }

    func close(ifOwning pane: BrowserPaneID) -> Bool {
        !owns(pane) || close()
    }

    func focus() {
        guard document != nil else { return }
        let target: NSView? = prompt == nil ? textView : promptField
        if let target { target.window?.makeFirstResponder(target) }
    }

    func releaseFocus() {
        if let textView, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
        if let promptField, let window = promptField.window,
           window.firstResponder === promptField || window.firstResponder === promptField.currentEditor() {
            window.makeFirstResponder(nil)
        }
    }

    @discardableResult
    func save() -> Bool {
        guard var document else { return false }
        do {
            try document.save(text)
            self.document = document
            FileOperationHistory.shared.invalidate("Saving an edited file cannot be undone as a file operation.")
            message = "Saved"
            didSave?()
            return true
        } catch { message = error.localizedDescription; return false }
    }

    @discardableResult
    func close(force: Bool = false) -> Bool {
        guard document != nil else { return true }
        guard !isClosing else { return false }
        isClosing = true
        defer { isClosing = false }
        if !force && isDirty {
            let alert = NSAlert()
            alert.messageText = "Save changes to \(document?.url.lastPathComponent ?? "file")?"
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: guard save() else { return false }
            case .alertSecondButtonReturn: break
            default: return false
            }
        }
        releaseFocus()
        document = nil
        paneID = nil
        textView = nil
        promptField = nil
        submitPrompt = nil
        didSave = nil
        return true
    }
}

struct VimEditorView: View {
    @ObservedObject var session: VimEditorSession
    let activate: () -> Void
    let cycleFocus: (Bool) -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.document?.url.lastPathComponent ?? "")
                if session.isDirty { Text("[+]") }
                Spacer()
                Button("Save") { session.save() }
                Button("Close") { session.close() }
            }.padding(8)
            VimEditorText(session: session, activate: activate, cycleFocus: cycleFocus).id(session.editID)
            HStack {
                if session.prompt != nil {
                    Text(String(session.prompt?.prefix(1) ?? ""))
                    VimPromptField(session: session, activate: activate, cycleFocus: cycleFocus)
                } else {
                    Text(session.mode.rawValue).fontWeight(.bold)
                }
                Text(session.message).lineLimit(2)
                Spacer()
            }.font(.system(.caption, design: .monospaced)).padding(8)
        }
    }
}

/// A native field editor handles IME composition and submits the committed text.
struct VimPromptField: NSViewRepresentable {
    let session: VimEditorSession
    let activate: () -> Void
    let cycleFocus: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> NSTextField {
        let field = VimPromptTextField(string: String((session.prompt ?? "").dropFirst()))
        field.activate = activate
        session.promptField = field
        context.coordinator.cycleFocus = cycleFocus
        field.isBordered = false
        field.drawsBackground = false
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.cell?.sendsActionOnEndEditing = false
        DispatchQueue.main.async { [weak field, weak session] in
            guard let field, let session, session.promptField === field, session.prompt != nil else { return }
            session.focus()
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        (field as? VimPromptTextField)?.activate = activate
        context.coordinator.cycleFocus = cycleFocus
    }

    private final class VimPromptTextField: NSTextField {
        var activate: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { activate?() }
            return accepted
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let session: VimEditorSession
        var cycleFocus: ((Bool) -> Void)?

        init(session: VimEditorSession) { self.session = session }

        @objc func submit(_ field: NSTextField) {
            guard let prompt = session.prompt else { return }
            let query = field.currentEditor()?.string ?? field.stringValue
            session.submitPrompt?(String(prompt.prefix(1)) + query)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                cycleFocus?(false)
                return true
            }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                cycleFocus?(true)
                return true
            }
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            session.prompt = nil
            session.focus()
            return true
        }
    }
}

struct VimEditorText: NSViewRepresentable {
    @ObservedObject var session: VimEditorSession
    let activate: () -> Void
    let cycleFocus: (Bool) -> Void
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let text = VimTextView()
        text.session = session
        text.activate = activate
        text.cycleFocus = cycleFocus
        session.textView = text
        session.submitPrompt = { [weak text] prompt in text?.executePrompt(prompt) }
        text.string = session.text
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        text.textColor = .textColor
        text.backgroundColor = .textBackgroundColor
        text.allowsUndo = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = text
        DispatchQueue.main.async { [weak text, weak session] in
            guard let text, let session, session.textView === text else { return }
            session.focus()
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? VimTextView else { return }
        text.session = session
        text.activate = activate
        text.cycleFocus = cycleFocus
        text.needsDisplay = true
    }
}

final class VimTextView: NSTextView {
    weak var session: VimEditorSession?
    var activate: (() -> Void)?
    var cycleFocus: ((Bool) -> Void)?
    var pending = ""
    var register = ""
    var lineRegister = false
    var anchor = 0
    var cursor = 0
    var search = ""
    var searchOrigin = 0
    var source: NSString { string as NSString }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { activate?() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        if session?.mode == .visual || session?.mode == .visualLine {
            session?.mode = .normal
        }
        super.mouseDown(with: event)
    }

    override func setSelectedRange(_ charRange: NSRange) {
        super.setSelectedRange(charRange)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let session, session.mode == .normal, selectedRange().length == 0,
              let layoutManager, let textContainer else { return }
        let location = min(selectedRange().location, source.length)
        var rect: NSRect
        if location < source.length {
            let range = source.rangeOfComposedCharacterSequence(at: location)
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        } else {
            rect = layoutManager.extraLineFragmentRect
            if rect.isEmpty {
                let previous = location > 0 ? source.rangeOfComposedCharacterSequence(at: location - 1) : NSRange(location: 0, length: 0)
                let glyphRange = layoutManager.glyphRange(forCharacterRange: previous, actualCharacterRange: nil)
                let previousRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                rect = NSRect(x: previousRect.maxX, y: previousRect.minY, width: 7, height: max(previousRect.height, font?.pointSize ?? 13))
            }
        }
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        rect.size.width = max(3, min(rect.width, 20))
        NSColor.controlAccentColor.withAlphaComponent(0.45).setFill()
        rect.fill(using: .sourceOver)
    }

    override func didChangeText() {
        super.didChangeText()
        session?.text = string
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        let key = event.charactersIgnoringModifiers ?? ""
        if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            pending = ""
            if session.prompt != nil { session.prompt = nil; session.focus(); return }
            if session.mode == .normal { session.close(); return }
            session.mode = .normal
            setSelectedRange(NSRange(location: min(selectedRange().location, source.length), length: 0))
            return
        }
        if session.mode == .insert { super.keyDown(with: event); return }
        if event.keyCode == 48, event.modifierFlags.intersection([.control, .option]).isEmpty {
            cycleFocus?(event.modifierFlags.contains(.shift))
            return
        }
        if event.modifierFlags.contains(.control) {
            if key == "r" { undoManager?.redo() }
            return
        }
        let visual = session.mode == .visual || session.mode == .visualLine
        if !visual { cursor = selectedRange().location }
        var input = event.characters ?? key
        // Kana input sources can report a Japanese character for the N key.
        // Keep repeat-search available after entering a Japanese query.
        if event.keyCode == 45, !search.isEmpty, !event.modifierFlags.contains(.option),
           input.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) {
            input = event.modifierFlags.contains(.shift) ? "N" : "n"
        }
        let sequence = pending + input
        pending = ""
        switch sequence {
        case "d" where visual, "y" where visual:
            let range = selectedRange()
            register = source.substring(with: range)
            lineRegister = session.mode == .visualLine
            if sequence == "d" { insertText("", replacementRange: range) }
            cursor = min(range.location, source.length)
            session.mode = .normal
        case "g", "d", "y": pending = sequence
        case "h": cursor = previousCharacter(cursor)
        case "l": cursor = nextCharacter(cursor)
        case "j": moveLine(1)
        case "k": moveLine(-1)
        case "w": moveWord(forward: true)
        case "b": moveWord(forward: false)
        case "gg": cursor = 0
        case "G": cursor = source.lineRange(for: NSRange(location: max(0, source.length - 1), length: 0)).location
        case "i": session.mode = .insert
        case "a": cursor = nextCharacter(cursor); session.mode = .insert
        case "o":
            let range = source.lineRange(for: NSRange(location: cursor, length: 0))
            cursor = NSMaxRange(range)
            setSelectedRange(NSRange(location: cursor, length: 0))
            insertText("\n", replacementRange: selectedRange())
            if cursor < source.length - 1 { setSelectedRange(NSRange(location: cursor, length: 0)) }
            session.mode = .insert
            return
        case "dd", "yy":
            let range = visual ? selectedRange() : source.lineRange(for: NSRange(location: cursor, length: 0))
            register = source.substring(with: range)
            lineRegister = !visual || session.mode == .visualLine
            if sequence == "dd" {
                var deletion = range
                // Deleting the final unterminated line also consumes its preceding separator.
                if lineRegister, NSMaxRange(range) == source.length, !register.hasSuffix("\n"),
                   range.location > 0, source.character(at: range.location - 1) == 10 {
                    deletion = NSRange(location: range.location - 1, length: range.length + 1)
                }
                insertText("", replacementRange: deletion)
            }
            cursor = min(range.location, source.length)
            session.mode = .normal
        case "p":
            guard !register.isEmpty else { return }
            let location = lineRegister ? NSMaxRange(source.lineRange(for: NSRange(location: cursor, length: 0))) : nextCharacter(cursor)
            var payload = register
            var insertionCursor = location
            if lineRegister && !visual {
                if location == source.length, location > 0, source.character(at: location - 1) != 10 {
                    // The current line has no terminator. Separate the pasted line while preserving its ending.
                    if payload.hasSuffix("\n") { payload.removeLast() }
                    payload = "\n" + payload
                    insertionCursor += 1
                } else if !payload.hasSuffix("\n") && location < source.length {
                    payload += "\n"
                }
            }
            insertText(payload, replacementRange: visual ? selectedRange() : NSRange(location: location, length: 0))
            cursor = min(visual ? selectedRange().location : insertionCursor, source.length)
            session.mode = .normal
        case "v", "V":
            if visual { session.mode = .normal } else {
                anchor = cursor
                session.mode = input == "v" ? .visual : .visualLine
            }
        case "/", ":": session.prompt = input; return
        case "n": find(reverse: false); return
        case "N": find(reverse: true); return
        case "u": undoManager?.undo(); cursor = selectedRange().location
        default: return
        }
        cursor = min(max(0, cursor), source.length)
        if session.mode == .visualLine {
            let lo = min(anchor, cursor), hi = max(anchor, cursor)
            setSelectedRange(source.lineRange(for: NSRange(location: lo, length: hi - lo)))
        } else if session.mode == .visual {
            let lo = min(anchor, cursor), hi = nextCharacter(max(anchor, cursor))
            setSelectedRange(NSRange(location: lo, length: hi - lo))
        } else { setSelectedRange(NSRange(location: cursor, length: 0)) }
        scrollRangeToVisible(selectedRange())
    }

    func executePrompt(_ prompt: String) {
        guard let session else { return }
        session.prompt = nil
        if prompt.hasPrefix(":") {
            switch String(prompt.dropFirst()) {
            case "w": session.save()
            case "wq": if session.save() { session.close(force: true) }
            case "q": session.close()
            case "q!": session.close(force: true)
            default: session.message = "Unknown command"
            }
        } else {
            search = String(prompt.dropFirst())
            find(reverse: false)
        }
        session.focus()
    }

    private func previousCharacter(_ index: Int) -> Int {
        guard index > 0 else { return 0 }
        return source.rangeOfComposedCharacterSequence(at: index - 1).location
    }

    private func nextCharacter(_ index: Int) -> Int {
        guard index < source.length else { return source.length }
        return NSMaxRange(source.rangeOfComposedCharacterSequence(at: index))
    }

    private func moveLine(_ delta: Int) {
        let current = source.lineRange(for: NSRange(location: cursor, length: 0))
        let column = cursor - current.location
        let target: NSRange
        if delta < 0 {
            guard current.location > 0 else { return }
            target = source.lineRange(for: NSRange(location: current.location - 1, length: 0))
        } else {
            guard NSMaxRange(current) < source.length else { cursor = source.length; return }
            target = source.lineRange(for: NSRange(location: NSMaxRange(current), length: 0))
        }
        cursor = min(target.location + column, max(target.location, NSMaxRange(target) - 1))
        if cursor < source.length { cursor = source.rangeOfComposedCharacterSequence(at: cursor).location }
    }

    private func moveWord(forward: Bool) {
        let whitespace = CharacterSet.whitespacesAndNewlines
        func isSpace(_ i: Int) -> Bool { UnicodeScalar(source.character(at: i)).map { whitespace.contains($0) } ?? false }
        if forward {
            while cursor < source.length && !isSpace(cursor) { cursor = nextCharacter(cursor) }
            while cursor < source.length && isSpace(cursor) { cursor = nextCharacter(cursor) }
        } else {
            cursor = previousCharacter(cursor)
            while cursor > 0 && isSpace(cursor) { cursor = previousCharacter(cursor) }
            while cursor > 0 && !isSpace(previousCharacter(cursor)) { cursor = previousCharacter(cursor) }
        }
    }

    private func find(reverse: Bool) {
        guard !search.isEmpty else { return }
        let start = selectedRange().location
        let range = reverse ? NSRange(location: 0, length: start) : NSRange(location: min(source.length, start + 1), length: max(0, source.length - start - 1))
        let options: NSString.CompareOptions = reverse ? [.backwards] : []
        var match = source.range(of: search, options: options, range: range)
        if match.location == NSNotFound { match = source.range(of: search, options: options) }
        if match.location != NSNotFound { cursor = match.location; setSelectedRange(NSRange(location: cursor, length: 0)); scrollRangeToVisible(match) }
    }
}
#endif
