#if os(macOS)
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MarkdownInlineHTML {
    /// Largest local image we are willing to inline as a `data:` URL.
    /// A pathological markdown could otherwise reference a multi-hundred-
    /// MB file and blow up the rendered document / memory.
    static let maxEmbeddedImageBytes = 25 * 1024 * 1024

    /// One budget per rendered document, shared by headings, tables and paragraphs.
    final class ImageBudget {
        let allowsExternalImages: Bool
        var remainingBytes = MarkdownInlineHTML.maxEmbeddedImageBytes
        var remainingPixels = 25_000_000
        var remainingImages = 128

        init(allowsExternalImages: Bool = false) {
            self.allowsExternalImages = allowsExternalImages
        }

        func embed(_ data: Data) -> String? {
            guard remainingImages > 0, data.count <= remainingBytes,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= remainingPixels / height,
                  let type = CGImageSourceGetType(source),
                  let mime = UTType(type as String)?.preferredMIMEType,
                  ["image/png", "image/jpeg", "image/gif", "image/webp", "image/tiff", "image/bmp", "image/heic", "image/heif"].contains(mime) else { return nil }
            remainingBytes -= data.count
            remainingPixels -= width * height
            remainingImages -= 1
            return "data:\(mime);base64,\(data.base64EncodedString())"
        }
    }

    private static let linkedImagePattern = try? NSRegularExpression(
        pattern: #"\[!\[([^\]]*)\]\(([^)]+)\)\]\(([^)]+)\)"#
    )
    private static let imagePattern = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)]+)\)"#)
    private static let linkPattern = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#)
    nonisolated private static let externalImagePattern = try? NSRegularExpression(
        pattern: #"!\[[^\]]*\]\(([^)]+)\)"#
    )

    static func inlineHTML(_ text: String, baseDirectory: URL? = nil, budget: ImageBudget) -> String {
        var html = escapeHTML(text)
        html = html.replacingOccurrences(of: #"`([^`]+)`"#, with: "<code>$1</code>", options: .regularExpression)
        html = html.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        html = html.replacingOccurrences(of: #"\*([^*]+)\*"#, with: "<em>$1</em>", options: .regularExpression)
        html = rewriteLinkedImages(in: html, baseDirectory: baseDirectory, budget: budget)
        html = rewriteImages(in: html, baseDirectory: baseDirectory, budget: budget)
        html = rewriteLinks(in: html)
        return html
    }

    /// Replace linked image badges such as
    /// `[![Rust](https://img.shields.io/...)](https://www.rust-lang.org/)`
    /// before normal link rewriting sees the inner image syntax.
    private static func rewriteLinkedImages(in html: String, baseDirectory: URL?, budget: ImageBudget) -> String {
        guard let regex = linkedImagePattern else { return html }
        let nsHTML = html as NSString
        let matches = regex.matches(
            in: html,
            range: NSRange(location: 0, length: nsHTML.length)
        )
        guard !matches.isEmpty else { return html }

        let result = nsHTML.mutableCopy() as! NSMutableString
        for match in matches.reversed() {
            let alt = nsHTML.substring(with: match.range(at: 1))
            let imageURL = nsHTML.substring(with: match.range(at: 2))
            let linkURL = nsHTML.substring(with: match.range(at: 3))

            let imageHTML = imageElement(alt: alt, rawURL: imageURL, baseDirectory: baseDirectory, budget: budget)
            let replacement: String
            if isSafeURL(linkURL) {
                replacement = "<a href=\"\(escapeAttribute(linkURL))\">\(imageHTML)</a>"
            } else {
                replacement = imageHTML
            }
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    private static func rewriteImages(in html: String, baseDirectory: URL?, budget: ImageBudget) -> String {
        guard let regex = imagePattern else { return html }
        let nsHTML = html as NSString
        let matches = regex.matches(
            in: html,
            range: NSRange(location: 0, length: nsHTML.length)
        )
        guard !matches.isEmpty else { return html }

        let result = nsHTML.mutableCopy() as! NSMutableString
        for match in matches.reversed() {
            let alt = nsHTML.substring(with: match.range(at: 1))
            let rawURL = nsHTML.substring(with: match.range(at: 2))
            result.replaceCharacters(in: match.range, with: imageElement(alt: alt, rawURL: rawURL, baseDirectory: baseDirectory, budget: budget))
        }
        return result as String
    }

    private static func imageElement(alt: String, rawURL: String, baseDirectory: URL?, budget: ImageBudget) -> String {
        // Remote (`http`/`https`) and already-embedded (`data:`) images
        // keep their original `src`: their loading is governed by the
        // document CSP (and, for remote, the "load external images"
        // toggle). A local file reference can never load that way —
        // `baseURL` is nil and the CSP doesn't allow `file:` — so read
        // the file ourselves and inline it as a `data:` URL, which the
        // hardened `img-src data:` policy already permits.
        let scheme = urlScheme(of: rawURL)
        switch scheme {
        case "http", "https":
            guard isSafeImageURL(rawURL) else { return escapeHTML(alt) }
            return "<img alt=\"\(escapeAttribute(alt))\" src=\"\(escapeAttribute(rawURL))\">"
        case "data":
            guard let comma = rawURL.firstIndex(of: ","),
                  rawURL[..<comma].hasSuffix(";base64"),
                  rawURL.utf8.count <= budget.remainingBytes * 2,
                  let bytes = Data(base64Encoded: String(rawURL[rawURL.index(after: comma)...])),
                  let dataURL = budget.embed(bytes) else { return escapeHTML(alt) }
            return "<img alt=\"\(escapeAttribute(alt))\" src=\"\(escapeAttribute(dataURL))\">"
        case "file", nil:
            if let dataURL = localImageDataURL(forRawURL: rawURL, baseDirectory: baseDirectory, budget: budget) {
                return "<img alt=\"\(escapeAttribute(alt))\" src=\"\(escapeAttribute(dataURL))\">"
            }
            // Couldn't resolve or read the file — degrade to alt text so
            // the document still reads cleanly instead of showing a
            // broken-image glyph.
            return escapeHTML(alt)
        default:
            // Unknown / disallowed scheme (e.g. `javascript:`): drop it.
            return escapeHTML(alt)
        }
    }

    /// Read a locally-referenced image and return it as a `data:` URL,
    /// or nil when the path can't be resolved, isn't a recognized image
    /// type, exceeds `maxEmbeddedImageBytes`, or can't be read.
    private static func localImageDataURL(forRawURL rawURL: String, baseDirectory: URL?, budget: ImageBudget) -> String? {
        guard let fileURL = resolveLocalImageURL(rawURL, baseDirectory: baseDirectory) else {
            return nil
        }
        guard budget.remainingImages > 0, budget.remainingBytes > 0 else { return nil }
        let data: Data?
        if budget.allowsExternalImages {
            data = try? PreviewTextLoader.readRegularFile(fileURL, limit: budget.remainingBytes)
        } else if let baseDirectory {
            data = readContainedImage(fileURL, in: baseDirectory, limit: budget.remainingBytes)
        } else {
            data = nil
        }
        guard let data else { return nil }
        return budget.embed(data)
    }

    // Open each path component relative to a directory descriptor. Symlinks
    // inside the document tree cannot redirect this read outside the tree.
    private static func readContainedImage(_ url: URL, in base: URL, limit: Int) -> Data? {
        let root = base.resolvingSymlinksInPath().standardizedFileURL
        let requested = url.resolvingSymlinksInPath().standardizedFileURL
        let prefix = root.path == "/" ? "/" : root.path + "/"
        guard requested.path.hasPrefix(prefix), requested.path != root.path else { return nil }
        let components = requested.path.dropFirst(prefix.count).split(separator: "/")
        guard let filename = components.last else { return nil }
        var directory = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        for part in components.dropLast() {
            let next = openat(directory, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            Darwin.close(directory)
            directory = next
        }
        let fd = openat(directory, String(filename), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        guard fd >= 0 else { return nil }
        return try? PreviewTextLoader.readRegularDescriptor(fd, limit: limit)
    }

    /// Turn a markdown image path into a filesystem URL. Strips an
    /// optional title (`![alt](path "title")`), percent-decodes, expands
    /// `~`, and resolves relative paths against the markdown file's own
    /// directory.
    private static func resolveLocalImageURL(_ rawURL: String, baseDirectory: URL?) -> URL? {
        var path = stripImageTitle(rawURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }

        if path.lowercased().hasPrefix("file://") {
            guard let url = URL(string: path), url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            return url.standardizedFileURL
        }

        if let decoded = path.removingPercentEncoding {
            path = decoded
        }

        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }

        guard let baseDirectory else { return nil }
        // Force the base to be treated as a directory: without a trailing
        // slash, a relative path would resolve against the directory's
        // *parent*, so `image.png` next to the markdown file would miss.
        let directory = URL(fileURLWithPath: baseDirectory.path, isDirectory: true)
        return URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL
    }

    /// Drop a trailing markdown image title — `path "title"` or
    /// `path 'title'` — leaving just the path/URL portion.
    private static func stripImageTitle(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        for quote in ["\"", "'"] where trimmed.contains(" \(quote)") && trimmed.hasSuffix(quote) {
            if let spaceQuoteRange = trimmed.range(of: " \(quote)") {
                return String(trimmed[trimmed.startIndex..<spaceQuoteRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return trimmed
    }

    /// Lowercased URL scheme, or nil when the string has no scheme
    /// (a bare relative or absolute filesystem path).
    private static func urlScheme(of rawURL: String) -> String? {
        let trimmed = stripImageTitle(rawURL)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let candidate = trimmed[trimmed.startIndex..<colon]
        // A real scheme is letters/digits/+-. only; anything else before
        // the colon (slash, space, dot of a filename) means it's a path.
        guard !candidate.isEmpty,
              candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
              candidate.first?.isLetter == true else {
            return nil
        }
        return candidate.lowercased()
    }

    /// Replace `[text](url)` runs with `<a href="…">…</a>` only when the
    /// URL uses a scheme we consider safe for an offline preview. Other
    /// schemes — most importantly `javascript:` and `data:` — are
    /// stripped and the link is rendered as plain text, so a malicious
    /// markdown file can't smuggle script execution through a link.
    /// The URL itself is also re-escaped after capture so an attacker
    /// can't use an `&quot;` in the URL to break out of the `href`
    /// attribute when WKWebView HTML-decodes the entity at parse time.
    private static func rewriteLinks(in html: String) -> String {
        guard let regex = linkPattern else { return html }
        let nsHTML = html as NSString
        let matches = regex.matches(
            in: html,
            range: NSRange(location: 0, length: nsHTML.length)
        )
        guard !matches.isEmpty else { return html }

        // Build the output by walking matches in reverse so the
        // ranges captured by NSRegularExpression stay valid even as
        // we splice replacement strings into the working buffer.
        let result = nsHTML.mutableCopy() as! NSMutableString
        for match in matches.reversed() {
            let label = nsHTML.substring(with: match.range(at: 1))
            let rawURL = nsHTML.substring(with: match.range(at: 2))

            let replacement: String
            if isSafeURL(rawURL) {
                replacement = "<a href=\"\(escapeAttribute(rawURL))\">\(label)</a>"
            } else {
                // Drop the URL entirely — keep just the link label so
                // the document still reads naturally without smuggling
                // an unsafe href into the DOM.
                replacement = label
            }
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    /// A URL is considered safe to render as a hyperlink when its
    /// scheme is one the preview is willing to open. The WKWebView
    /// navigation delegate enforces the same allow-list at click time;
    /// this check at HTML-generation time means unsafe URLs never
    /// reach the DOM in the first place.
    private static func isSafeURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // A scheme is the chunk before the first `:` — but parens,
        // spaces, and other non-scheme characters before that disqualify
        // it (markdown lets free text appear in URL position).
        guard let colon = trimmed.firstIndex(of: ":") else {
            // No scheme: treat as relative. Preview disallows relative
            // navigation because `baseURL` is nil, but the href is
            // harmless either way.
            return true
        }
        let scheme = trimmed[trimmed.startIndex..<colon].lowercased()
        let schemeAllowed: Set<String> = ["http", "https", "mailto"]
        return schemeAllowed.contains(scheme)
    }

    private static func isSafeImageURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else {
            return true
        }
        let scheme = trimmed[trimmed.startIndex..<colon].lowercased()
        let schemeAllowed: Set<String> = ["http", "https", "data"]
        return schemeAllowed.contains(scheme)
    }

    /// True when the markdown source references at least one image that
    /// would be fetched over the network (`http` / `https`). Embedded
    /// `data:` images and local/relative paths don't count. This drives
    /// whether the preview offers a "load external images" button at
    /// all — there is no point showing it for a document that has no
    /// remote images to load.
    ///
    /// The pattern matches the same `![alt](url)` syntax the renderer
    /// rewrites, so it also catches the inner image of a linked-image
    /// badge `[![alt](imgURL)](linkURL)`.
    nonisolated static func containsExternalImageReference(in markdown: String, baseDirectory: URL? = nil) -> Bool {
        guard let regex = externalImagePattern else { return false }
        let nsMarkdown = markdown as NSString
        guard markdown.utf8.count <= 4 * 1024 * 1024 else { return false }
        let matches = regex.matches(
            in: markdown,
            range: NSRange(location: 0, length: nsMarkdown.length)
        )
        for match in matches {
            let raw = nsMarkdown.substring(with: match.range(at: 1))
            if isExternalImageURL(raw) { return true }
            if let baseDirectory, !raw.lowercased().hasPrefix("data:") {
                let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let decoded = path.removingPercentEncoding ?? path
                if decoded.hasPrefix("/") || decoded.hasPrefix("~") || decoded.lowercased().hasPrefix("file:") || decoded.split(separator: "/").contains("..") {
                    return true
                }
                let root = baseDirectory.resolvingSymlinksInPath().standardizedFileURL.path
                let candidate = baseDirectory.appendingPathComponent(decoded).resolvingSymlinksInPath().standardizedFileURL.path
                if !candidate.hasPrefix(root == "/" ? "/" : root + "/") { return true }
            }
        }
        return false
    }

    nonisolated private static func isExternalImageURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else {
            return false
        }
        let scheme = trimmed[trimmed.startIndex..<colon].lowercased()
        return scheme == "http" || scheme == "https"
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Attribute-safe escaping for values placed inside a double-quoted
    /// `href`. Re-encodes `&quot;` that arrived from the initial
    /// `escapeHTML` pass so the WKWebView's HTML decoder cannot turn it
    /// back into a literal `"` and close the attribute.
    private static func escapeAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
#endif
