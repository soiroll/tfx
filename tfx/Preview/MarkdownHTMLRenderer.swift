#if os(macOS)
import Foundation

enum MarkdownHTMLRenderer {
    nonisolated static let maxDocumentBytes = 4 * 1024 * 1024

    struct Result {
        let html: String
        let isRendered: Bool
    }

    private enum TableAlignment {
        case leading
        case center
        case trailing
    }

    private enum ListKind {
        case unordered
        case ordered
    }

    static func htmlDocument(
        for markdown: String,
        allowsExternalImages: Bool = false,
        baseDirectory: URL? = nil,
        cancellation: PreviewLoadCancellation
    ) -> String? {
        renderDocument(for: markdown, allowsExternalImages: allowsExternalImages, baseDirectory: baseDirectory, cancellation: cancellation)?.html
    }

    static func renderDocument(
        for markdown: String,
        allowsExternalImages: Bool = false,
        baseDirectory: URL? = nil,
        cancellation: PreviewLoadCancellation
    ) -> Result? {
        guard !cancellation.isCancelled else { return nil }
        // HTML rendering may expand text greatly; raw source remains available.
        guard markdown.utf8.count <= maxDocumentBytes else {
            return Result(html: oversizedDocumentHTML, isRendered: false)
        }
        let lines = markdown.components(separatedBy: .newlines)
        guard lines.count <= 50_000, lines.allSatisfy({ $0.utf8.count <= 64 * 1024 }) else {
            return Result(html: oversizedDocumentHTML, isRendered: false)
        }
        let budget = MarkdownInlineHTML.ImageBudget(allowsExternalImages: allowsExternalImages)
        guard let body = markdownToHTML(lines, baseDirectory: baseDirectory, budget: budget, cancellation: cancellation) else { return nil }
        guard !cancellation.isCancelled else { return nil }

        return Result(html: MarkdownHTMLDocument.document(body: body, allowsExternalImages: allowsExternalImages), isRendered: true)
    }

    nonisolated static var oversizedDocumentHTML: String {
        MarkdownHTMLDocument.document(
            body: "<p>Document too large for rendered preview. Use source view.</p>",
            allowsExternalImages: false
        )
    }

    private static func markdownToHTML(_ lines: [String], baseDirectory: URL?, budget: MarkdownInlineHTML.ImageBudget, cancellation: PreviewLoadCancellation) -> String? {
        var html: [String] = []
        var paragraph: [String] = []
        var listItems: [String] = []
        var listKind: ListKind?
        var codeBlock: [String] = []
        var isInCodeBlock = false
        var remainingTableCells = 100_000

        func flushParagraph() {
            guard !cancellation.isCancelled else { return }
            guard !paragraph.isEmpty else { return }
            html.append("<p>\(MarkdownInlineHTML.inlineHTML(paragraph.joined(separator: " "), baseDirectory: baseDirectory, budget: budget))</p>")
            paragraph.removeAll()
        }

        func flushList() {
            guard !cancellation.isCancelled else { return }
            guard !listItems.isEmpty else { return }
            switch listKind {
            case .ordered:
                html.append("<ol>\(listItems.joined())</ol>")
            case .unordered, nil:
                html.append("<ul>\(listItems.joined())</ul>")
            }
            listItems.removeAll()
            listKind = nil
        }

        func appendListItem(_ body: String, kind: ListKind) {
            if let listKind, listKind != kind {
                flushList()
            }
            listKind = kind
            listItems.append("<li>\(MarkdownInlineHTML.inlineHTML(body, baseDirectory: baseDirectory, budget: budget))</li>")
        }

        func flushCodeBlock() {
            guard !cancellation.isCancelled else { return }
            guard !codeBlock.isEmpty else { return }
            html.append("<pre><code>\(MarkdownInlineHTML.escapeHTML(codeBlock.joined(separator: "\n")))</code></pre>")
            codeBlock.removeAll()
        }

        var index = 0

        while index < lines.count {
            if index.isMultiple(of: 50), cancellation.isCancelled {
                return nil
            }

            let rawLine = lines[index]
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") {
                if isInCodeBlock {
                    flushCodeBlock()
                    isInCodeBlock = false
                } else {
                    flushParagraph()
                    flushList()
                    isInCodeBlock = true
                }
                index += 1
                continue
            }

            if isInCodeBlock {
                codeBlock.append(rawLine)
                index += 1
                continue
            }

            if line.isEmpty {
                flushParagraph()
                flushList()
            } else if horizontalRuleHTML(for: line) != nil {
                flushParagraph()
                flushList()
                html.append("<hr>")
            } else if let table = tableHTML(startingAt: index, in: lines, baseDirectory: baseDirectory, budget: budget, remainingCells: &remainingTableCells) {
                flushParagraph()
                flushList()
                html.append(table.html)
                index = table.nextIndex
                continue
            } else if let heading = headingHTML(for: line, baseDirectory: baseDirectory, budget: budget) {
                flushParagraph()
                flushList()
                html.append(heading)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushParagraph()
                appendListItem(String(line.dropFirst(2)), kind: .unordered)
            } else if let orderedListBody = orderedListItemBody(for: line) {
                flushParagraph()
                appendListItem(orderedListBody, kind: .ordered)
            } else if line.hasPrefix("> [!"), let end = line.firstIndex(of: "]") {
                flushParagraph()
                flushList()
                let title = String(line[line.index(line.startIndex, offsetBy: 4)..<end])
                let allowed = ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"]
                if allowed.contains(title.uppercased()) {
                    var body: [String] = []
                    let trailing = String(line[line.index(after: end)...]).trimmingCharacters(in: .whitespaces)
                    if !trailing.isEmpty { body.append(trailing) }
                    index += 1
                    while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                        let quoted = lines[index].trimmingCharacters(in: .whitespaces)
                        body.append(String(quoted.dropFirst()).trimmingCharacters(in: .whitespaces))
                        index += 1
                    }
                    html.append("<blockquote class=\"callout\"><strong>\(MarkdownInlineHTML.escapeHTML(title.capitalized))</strong><p>\(MarkdownInlineHTML.inlineHTML(body.joined(separator: " "), baseDirectory: baseDirectory, budget: budget))</p></blockquote>")
                    continue
                }
                html.append("<blockquote>\(MarkdownInlineHTML.inlineHTML(String(line.dropFirst(2)), baseDirectory: baseDirectory, budget: budget))</blockquote>")
            } else if line.hasPrefix("> ") {
                flushParagraph()
                flushList()
                html.append("<blockquote>\(MarkdownInlineHTML.inlineHTML(String(line.dropFirst(2)), baseDirectory: baseDirectory, budget: budget))</blockquote>")
            } else {
                flushList()
                paragraph.append(line)
            }

            index += 1
        }

        if isInCodeBlock {
            flushCodeBlock()
        }
        flushParagraph()
        flushList()

        guard !cancellation.isCancelled else { return nil }
        return html.joined(separator: "\n")
    }

    private static func headingHTML(for line: String, baseDirectory: URL?, budget: MarkdownInlineHTML.ImageBudget) -> String? {
        let markerCount = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(markerCount), line.dropFirst(markerCount).hasPrefix(" ") else {
            return nil
        }

        let level = markerCount
        let text = line.dropFirst(markerCount + 1)
        return "<h\(level)>\(MarkdownInlineHTML.inlineHTML(String(text), baseDirectory: baseDirectory, budget: budget))</h\(level)>"
    }

    private static func horizontalRuleHTML(for line: String) -> String? {
        let marker = line.replacingOccurrences(of: " ", with: "")
        guard marker.count >= 3, marker.allSatisfy({ $0 == "-" }) else {
            return nil
        }
        return "<hr>"
    }

    private static func orderedListItemBody(for line: String) -> String? {
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let suffix = line.dropFirst(digits.count)
        guard suffix.hasPrefix(". ") else { return nil }
        return String(suffix.dropFirst(2))
    }

    private static func tableHTML(startingAt index: Int, in lines: [String], baseDirectory: URL?, budget: MarkdownInlineHTML.ImageBudget, remainingCells: inout Int) -> (html: String, nextIndex: Int)? {
        guard index + 1 < lines.count else { return nil }

        let headerLine = lines[index].trimmingCharacters(in: .whitespaces)
        let delimiterLine = lines[index + 1].trimmingCharacters(in: .whitespaces)
        guard headerLine.contains("|"), delimiterLine.contains("|") else { return nil }

        let headers = tableCells(in: headerLine)
        guard !headers.isEmpty, headers.count <= 256, remainingCells >= headers.count else { return nil }
        guard let alignments = tableDelimiterAlignments(for: tableCells(in: delimiterLine)),
              alignments.count == headers.count else {
            return nil
        }

        var rows: [[String]] = []
        var nextIndex = index + 2
        while nextIndex < lines.count, rows.count < remainingCells / headers.count - 1 {
            let line = lines[nextIndex].trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.contains("|") else { break }
            rows.append(normalizedTableCells(tableCells(in: line), count: headers.count))
            nextIndex += 1
        }

        remainingCells -= (rows.count + 1) * headers.count
        let headerHTML = zip(headers, alignments)
            .map { header, alignment in
                "<th\(tableStyleAttribute(for: alignment))>\(MarkdownInlineHTML.inlineHTML(header, baseDirectory: baseDirectory, budget: budget))</th>"
            }
            .joined()
        let bodyHTML = rows
            .map { row in
                let cells = zip(row, alignments)
                    .map { cell, alignment in
                        "<td\(tableStyleAttribute(for: alignment))>\(MarkdownInlineHTML.inlineHTML(cell, baseDirectory: baseDirectory, budget: budget))</td>"
                    }
                    .joined()
                return "<tr>\(cells)</tr>"
            }
            .joined()

        return (
            """
            <table>
            <thead><tr>\(headerHTML)</tr></thead>
            <tbody>\(bodyHTML)</tbody>
            </table>
            """,
            nextIndex
        )
    }

    private static func tableCells(in line: String) -> [String] {
        var characters = line.trimmingCharacters(in: .whitespaces)[...]
        if characters.first == "|" {
            characters.removeFirst()
        }
        if characters.last == "|" {
            characters.removeLast()
        }

        var cells: [String] = []
        var current = ""
        var isEscaped = false

        for character in characters {
            if isEscaped {
                if character != "|" {
                    current.append("\\")
                }
                current.append(character)
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }

        if isEscaped {
            current.append("\\")
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func tableDelimiterAlignments(for cells: [String]) -> [TableAlignment?]? {
        guard !cells.isEmpty else { return nil }

        var alignments: [TableAlignment?] = []
        for cell in cells {
            var marker = cell.trimmingCharacters(in: .whitespaces)
            let alignsLeft = marker.hasPrefix(":")
            let alignsRight = marker.hasSuffix(":")

            if alignsLeft {
                marker.removeFirst()
            }
            if alignsRight, !marker.isEmpty {
                marker.removeLast()
            }

            guard marker.count >= 1, marker.allSatisfy({ $0 == "-" }) else {
                return nil
            }

            if alignsLeft && alignsRight {
                alignments.append(.center)
            } else if alignsLeft {
                alignments.append(.leading)
            } else if alignsRight {
                alignments.append(.trailing)
            } else {
                alignments.append(nil)
            }
        }

        return alignments
    }

    private static func normalizedTableCells(_ cells: [String], count: Int) -> [String] {
        if cells.count == count {
            return cells
        }
        if cells.count > count {
            return Array(cells.prefix(count))
        }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private static func tableStyleAttribute(for alignment: TableAlignment?) -> String {
        switch alignment {
        case .leading:
            return #" style="text-align: left""#
        case .center:
            return #" style="text-align: center""#
        case .trailing:
            return #" style="text-align: right""#
        case nil:
            return ""
        }
    }
}
#endif
