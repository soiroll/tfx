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
    var paneID: BrowserPaneID?
    init() { EditorSessionRegistry.sessions.add(self) }
    var restoreEditorFocus: (() -> Void)?
    var submitPrompt: ((String) -> Void)?
    var didSave: (() -> Void)?
    var isDirty: Bool { document.map { $0.encoded(text) != $0.original } ?? false }

    func open(_ document: EditorDocument, pane: BrowserPaneID) {
        self.document = document
        text = document.text
        paneID = pane
        mode = .normal
        prompt = nil
        message = ""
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
        document = nil
        paneID = nil
        return true
    }
}

struct VimEditorView: View {
    @ObservedObject var session: VimEditorSession
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.document?.url.lastPathComponent ?? "")
                if session.isDirty { Text("[+]") }
                Spacer()
                Button("Save") { session.save() }
                Button("Close") { session.close() }
            }.padding(8)
            VimEditorText(session: session).id(session.document?.url)
            HStack {
                if session.prompt != nil {
                    Text(String(session.prompt?.prefix(1) ?? ""))
                    VimPromptField(session: session)
                } else {
                    Text(session.mode.rawValue).fontWeight(.bold)
                }
                Text(session.message).lineLimit(2)
                Spacer()
            }.font(.system(.caption, design: .monospaced)).padding(8)
        }
        .background(EditorPointerGuard(session: session))
    }
}

/// A native field editor handles IME composition and submits the committed text.
struct VimPromptField: NSViewRepresentable {
    let session: VimEditorSession

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: String((session.prompt ?? "").dropFirst()))
        field.isBordered = false
        field.drawsBackground = false
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.cell?.sendsActionOnEndEditing = false
        DispatchQueue.main.async { [weak field] in
            guard let field else { return }
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let session: VimEditorSession

        init(session: VimEditorSession) { self.session = session }

        @objc func submit(_ field: NSTextField) {
            guard let prompt = session.prompt else { return }
            let query = field.currentEditor()?.string ?? field.stringValue
            session.submitPrompt?(String(prompt.prefix(1)) + query)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() else { return false }
            session.prompt = nil
            session.restoreEditorFocus?()
            return true
        }
    }
}

struct VimEditorText: NSViewRepresentable {
    @ObservedObject var session: VimEditorSession
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let text = VimTextView()
        text.session = session
        session.submitPrompt = { [weak text] prompt in text?.executePrompt(prompt) }
        session.restoreEditorFocus = { [weak text, weak session] in
            DispatchQueue.main.async {
                guard let text, let session, session.document != nil, session.prompt == nil else { return }
                text.window?.makeFirstResponder(text)
            }
        }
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
        DispatchQueue.main.async { text.window?.makeFirstResponder(text) }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? VimTextView else { return }
        text.session = session
        text.needsDisplay = true
    }
}

final class VimTextView: NSTextView {
    weak var session: VimEditorSession?
    var pending = ""
    var register = ""
    var lineRegister = false
    var anchor = 0
    var cursor = 0
    var search = ""
    var searchOrigin = 0
    var source: NSString { string as NSString }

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
            if session.prompt != nil { session.prompt = nil; session.restoreEditorFocus?(); return }
            if session.mode == .normal { session.close(); return }
            session.mode = .normal
            setSelectedRange(NSRange(location: min(selectedRange().location, source.length), length: 0))
            return
        }
        if session.mode == .insert { super.keyDown(with: event); return }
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
        session.restoreEditorFocus?()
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
