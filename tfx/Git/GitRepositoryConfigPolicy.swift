#if os(macOS)
import Foundation

/// A deliberately limited subset of the local config written by ordinary
/// init and clone. Every accepted key has an explicit value grammar. Git's
/// other configuration syntax and settings are unsupported.
nonisolated enum GitRepositoryConfigPolicy {
    private struct Section: Hashable {
        let name: String
        let subsection: String?
    }

    private struct Key: Hashable {
        let section: Section
        let name: String
    }

    private static let horizontalSpace = CharacterSet(charactersIn: " \t")

    static func permits(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Reject control characters, continuations and escapes even in
        // comments, so parsing never depends on Git's more permissive syntax.
        guard normalized.utf8.allSatisfy({ byte in
            byte == 9 || byte == 10 || (byte >= 32 && byte != 127 && byte != 92)
        }) else { return false }

        var currentSection: Section?
        var seen: Set<Key> = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = trim(String(rawLine))
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") {
                guard let section = parseSection(line) else { return false }
                currentSection = section
                continue
            }
            guard let section = currentSection, let equals = line.firstIndex(of: "=") else { return false }
            let name = trim(String(line[..<equals]))
            let rawValue = trim(String(line[line.index(after: equals)...]))
            guard isASCIIName(name), let value = parseValue(rawValue) else { return false }
            let key = Key(section: section, name: name.lowercased())
            guard seen.insert(key).inserted, permits(key, value: value) else { return false }
        }
        return true
    }

    private static func parseSection(_ line: String) -> Section? {
        guard line.hasSuffix("]") else { return nil }
        let body = String(line.dropFirst().dropLast())
        if isASCIIName(body), body.lowercased() == "core" {
            return Section(name: "core", subsection: nil)
        }
        guard let space = body.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let name = String(body[..<space])
        let quoted = trim(String(body[space...]))
        guard isASCIIName(name), ["remote", "branch"].contains(name.lowercased()),
              quoted.hasPrefix("\""), quoted.hasSuffix("\""), quoted.count > 2 else { return nil }
        let subsection = String(quoted.dropFirst().dropLast())
        guard isRefPath(subsection) else { return nil }
        return Section(name: name.lowercased(), subsection: subsection)
    }

    private static func parseValue(_ raw: String) -> String? {
        let value: String
        if raw.hasPrefix("\"") {
            guard raw.hasSuffix("\""), raw.count >= 2 else { return nil }
            value = String(raw.dropFirst().dropLast())
        } else {
            value = raw
        }
        guard !value.isEmpty, !value.contains("\""), !value.contains("#"), !value.contains(";"),
              !value.contains("\t") else { return nil }
        return value
    }

    private static func permits(_ key: Key, value: String) -> Bool {
        switch (key.section.name, key.name) {
        case ("core", "repositoryformatversion"):
            return value == "0"
        case ("core", "bare"):
            return value.lowercased() == "false"
        case ("core", "filemode"), ("core", "logallrefupdates"), ("core", "ignorecase"),
             ("core", "precomposeunicode"), ("core", "symlinks"):
            return ["true", "false"].contains(value.lowercased())
        case ("remote", "url"):
            return isOrdinaryURL(value)
        case ("remote", "fetch"):
            return isFetchRefspec(value)
        case ("branch", "remote"):
            return value == "." || isRefPath(value)
        case ("branch", "merge"):
            return isBranchRef(value)
        default:
            return false
        }
    }

    private static func isOrdinaryURL(_ value: String) -> Bool {
        // Git uses transport::address and unknown URL schemes to select
        // remote helpers. Standard clone URLs and local paths are permitted.
        if value.prefix(while: { $0 != "/" }).contains("::") { return false }
        if let separator = value.range(of: "://") {
            return ["https", "http", "ssh", "git", "file"].contains(String(value[..<separator.lowerBound]))
        }
        return true
    }

    static func isBranchRef(_ value: String) -> Bool {
        value.hasPrefix("refs/heads/") && isRefPath(String(value.dropFirst("refs/heads/".count)))
    }

    private static func isFetchRefspec(_ value: String) -> Bool {
        let spec = value.hasPrefix("+") ? value.dropFirst() : value[...]
        let sides = spec.split(separator: ":", omittingEmptySubsequences: false)
        guard sides.count == 2, sides.allSatisfy({ $0.hasPrefix("refs/") }) else { return false }
        let counts = sides.map { $0.filter { $0 == "*" }.count }
        guard counts[0] == counts[1], counts[0] <= 1 else { return false }
        return sides.allSatisfy { isRefPath($0.replacingOccurrences(of: "*", with: "x")) }
    }

    private static func isRefPath(_ value: String) -> Bool {
        guard !value.isEmpty, value != "@", !value.hasSuffix("."),
              !value.contains(".."), !value.contains("@{"),
              value.utf8.allSatisfy({ byte in
                  // Git forbids spaces, controls and these punctuation
                  // characters in refs. Restrict quotes as well for config.
                  byte > 32 && byte != 127 && ![34, 42, 58, 63, 91, 92, 94, 126].contains(byte)
              }) else { return false }
        return value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock")
        }
    }

    private static func isASCIIName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
    }

    private static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: horizontalSpace)
    }
}
#endif
