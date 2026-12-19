#if os(macOS)
import Foundation

/// Compile bare template tokens into shell positional-parameter references.
/// The command body contains only author-supplied code and generated references;
/// values from the filesystem are separate process arguments.
enum UserCommandTemplate {
    struct Compiled {
        let body: String
        let arguments: [String]
    }

    private enum Context: Equatable {
        case singleQuote, doubleQuote, ansiQuote, parentheses, parameter
    }

    static func compile(_ source: String, values: [String: [String]]) throws -> Compiled {
        guard !source.contains("\0") else { throw UserCommandExecutionError.invalidTemplate }
        let characters = Array(source)
        var contexts: [Context] = []
        var body = ""
        var dataArguments: [String] = []
        var wordPrefix = ""
        var index = 0
        var hasUnsupportedSyntax = false
        var hasComplexPrefix = false

        func nextIs(_ character: Character) -> Bool {
            index + 1 < characters.count && characters[index + 1] == character
        }

        func token(at index: Int) -> (String, [String])? {
            guard index < characters.count, characters[index] == "{" else { return nil }
            for (token, arguments) in values where characters[index...].starts(with: token) {
                return (token, arguments)
            }
            return nil
        }

        while index < characters.count {
            let character = characters[index]
            let context = contexts.last

            if let (token, values) = token(at: index) {
                let end = index + token.count
                let isAssignment = token != "{paths}" && validAssignmentPrefix(wordPrefix)
                guard context == nil, !hasComplexPrefix,
                      wordPrefix.isEmpty || isAssignment,
                      end == characters.count || isWordBoundary(characters[end]) else {
                    throw UserCommandExecutionError.ambiguousToken(token)
                }
                let start = dataArguments.count + 1
                dataArguments.append(contentsOf: values)
                let references = (start..<(start + values.count)).map { "\"${\($0)}\"" }
                body += references.joined(separator: " ")
                wordPrefix += token
                index = end
                continue
            }

            if context == .singleQuote || context == .ansiQuote {
                if context == .ansiQuote && character == "\\", index + 1 < characters.count {
                    if let (token, _) = token(at: index + 1) {
                        throw UserCommandExecutionError.ambiguousToken(token)
                    }
                    body.append(character)
                    body.append(characters[index + 1])
                    index += 2
                    continue
                }
                if character == "'" { contexts.removeLast() }
                body.append(character)
                index += 1
                continue
            }

            if character == "\\", index + 1 < characters.count {
                if let (token, _) = token(at: index + 1) {
                    throw UserCommandExecutionError.ambiguousToken(token)
                }
                body.append(character)
                let escaped = characters[index + 1]
                body.append(escaped)
                if escaped == "\n" {
                    // Shells remove a line continuation before tokenization.
                    // It can join otherwise separate expansion operators.
                    hasUnsupportedSyntax = true
                } else {
                    wordPrefix.append(escaped)
                }
                index += 2
                continue
            }

            // Leave shell expansions such as ${HOME} untouched. A tfx token
            // nested inside one of these expansions is ambiguous and rejected.
            if character == "$", nextIs("{") || nextIs("(") || (nextIs("'") && context != .doubleQuote) {
                let opening = characters[index + 1]
                switch opening {
                case "{": contexts.append(.parameter)
                case "(":
                    contexts.append(.parentheses)
                    hasComplexPrefix = true
                    if index + 2 < characters.count, characters[index + 2] == "(" {
                        hasUnsupportedSyntax = true
                    }
                default: contexts.append(.ansiQuote)
                }
                body.append(character)
                body.append(opening)
                wordPrefix += String([character, opening])
                index += 2
                continue
            }

            if character == "`" {
                // Backticks and here-documents have separate quoting rules.
                // Do not try to substitute template tokens in those scripts.
                hasUnsupportedSyntax = true
            }

            // Bash also supports legacy arithmetic expansion `$[...]`.
            // Its contents can recursively interpret argument values as code.
            if character == "$", nextIs("[") {
                hasUnsupportedSyntax = true
            }

            if context == .doubleQuote {
                if character == "\"" { contexts.removeLast() }
                body.append(character)
                index += 1
                continue
            }

            if character == "#", wordPrefix.isEmpty, context != .parameter {
                // Comments are copied verbatim. Their contents are not tokens.
                while index < characters.count, characters[index] != "\n" {
                    body.append(characters[index])
                    index += 1
                }
                continue
            }

            switch character {
            case "'": contexts.append(.singleQuote)
            case "\"": contexts.append(.doubleQuote)
            case "(":
                contexts.append(.parentheses)
                hasComplexPrefix = true
                if nextIs("(") { hasUnsupportedSyntax = true }
            case ")" where context == .parentheses: contexts.removeLast()
            case ")": hasComplexPrefix = true
            case "[" where nextIs("["): hasComplexPrefix = true
            case "}" where context == .parameter: contexts.removeLast()
            case "<" where nextIs("<"): hasUnsupportedSyntax = true
            default: break
            }
            body.append(character)
            if (contexts.isEmpty || contexts.last == .parentheses) && isWordBoundary(character) {
                wordPrefix = ""
            } else {
                wordPrefix.append(character)
            }
            index += 1
        }

        if !dataArguments.isEmpty && (hasUnsupportedSyntax || !contexts.isEmpty) {
            throw UserCommandExecutionError.invalidTemplate
        }
        return Compiled(body: body, arguments: dataArguments)
    }

    private static func isWordBoundary(_ character: Character) -> Bool {
        " \t\n;|&<>()".contains(character)
    }

    private static func validAssignmentPrefix(_ prefix: String) -> Bool {
        guard prefix.hasSuffix("="), let first = prefix.utf8.first,
              first == 95 || (65...90).contains(first) || (97...122).contains(first) else { return false }
        return prefix.utf8.dropLast().allSatisfy { byte in
            byte == 95 || (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
        }
    }
}

enum UserCommandExecutionError: LocalizedError {
    case unsupportedShell
    case ambiguousToken(String)
    case invalidTemplate

    var errorDescription: String? {
        switch self {
        case .unsupportedShell:
            return String(localized: "User commands require /bin/sh, /bin/bash, or /bin/zsh without additional shell arguments.")
        case .ambiguousToken(let token):
            return String(localized: "Use \(token) as a bare shell argument or variable assignment. Quoted, escaped, embedded, and complex shell contexts for template tokens are unsupported.")
        case .invalidTemplate:
            return String(localized: "This command template contains unsupported shell syntax. Do not combine template tokens with here-documents, backticks, arithmetic expressions, or line continuations.")
        }
    }
}
#endif
