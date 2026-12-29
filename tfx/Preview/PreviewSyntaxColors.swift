#if os(macOS)
import AppKit

/// Local, bounded lexical coloring for common source formats.
enum PreviewSyntaxColors {
    nonisolated static let extensions: Set<String> = ["swift", "m", "h", "c", "cpp", "cc", "hpp", "rs", "go", "py", "js", "jsx", "ts", "tsx", "java", "kt", "rb", "sh", "bash", "zsh", "css", "html", "xml", "sql"]

    static func apply(to view: NSTextView, url: URL, dark: Bool) {
        guard extensions.contains(url.pathExtension.lowercased()), let storage = view.textStorage else { return }
        let background = color(dark ? 0x0d1117 : 0xffffff)
        view.drawsBackground = true
        view.backgroundColor = background
        view.enclosingScrollView?.drawsBackground = true
        view.enclosingScrollView?.backgroundColor = background
        let length = storage.length
        storage.addAttribute(.foregroundColor, value: color(dark ? 0xc9d1d9 : 0x24292f), range: NSRange(location: 0, length: length))
        // Long documents retain plain text to keep selecting and scrolling responsive.
        guard length <= 1_048_576 else { return }
        let rules: [(String, Int)] = [
            (#"\b(?:class|struct|enum|protocol|extension|func|let|var|const|function|return|if|else|for|while|switch|case|break|continue|import|from|export|public|private|static|async|await|try|catch|throw|throws|def|in|as|is|true|false|nil|null|None|True|False|new|self|this)\b"#, dark ? 0xff7b72 : 0xcf222e),
            (#"\b[0-9]+(?:\.[0-9]+)?\b"#, dark ? 0x79c0ff : 0x0550ae),
            (#"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, dark ? 0xa5d6ff : 0x0a3069),
            (#"//[^\n]*|#[^\n]*|/\*[\s\S]*?\*/"#, dark ? 0x8b949e : 0x6e7781)
        ]
        for (pattern, rgb) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            regex.enumerateMatches(in: view.string, range: NSRange(location: 0, length: length)) { match, _, _ in
                if let match { storage.addAttribute(.foregroundColor, value: color(rgb), range: match.range) }
            }
        }
    }

    private static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
#endif
