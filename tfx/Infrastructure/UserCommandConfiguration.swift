#if os(macOS)
import AppKit
import Combine
import CryptoKit
import Foundation

struct UserCommand: Identifiable, Equatable {
    enum Target: String {
        case file
        case folder
        case current
        case any
    }

    enum Selection: String {
        case single
        case multiple
        case any
    }

    let id = UUID()
    var name: String
    var run: String
    var extensions: Set<String> = []
    var target: Target = .any
    var selection: Selection = .any
    var requireGit = false
    var terminal = false
    var shortcut: ShortcutInfo?
    var shell: String?

    func matches(selection items: [FileItem], isGitRepository: Bool) -> Bool {
        if requireGit && !isGitRepository {
            return false
        }

        if target == .current {
            return true
        }

        guard !items.isEmpty else { return false }

        switch selection {
        case .single where items.count != 1:
            return false
        case .multiple where items.count < 2:
            return false
        default:
            break
        }

        for item in items {
            if target == .file && item.isDirectory {
                return false
            }
            if target == .folder && !item.isDirectory {
                return false
            }
            if !extensions.isEmpty, !extensions.contains("*") {
                let itemExtension = item.url.pathExtension.lowercased()
                if !extensions.contains(itemExtension) {
                    return false
                }
            }
        }

        return true
    }
}

@MainActor
final class UserCommandStore: ObservableObject {
    @Published private(set) var commands: [UserCommand] = []
    @Published private(set) var configurationError: String?

    init() {
        reload()
    }

    func reload() {
        reload(source: Result { try DesignConfigurationLoader.loadSource() })
    }

    func reload(source: Result<String, Error>) {
        do {
            commands = try UserCommandConfigurationLoader.parse(source.get())
            UserCommandApprovalStore.shared.retainApprovals(for: commands)
            configurationError = nil
        } catch {
            commands = []
            UserCommandApprovalStore.shared.revokeAll()
            configurationError = error.localizedDescription
        }
    }

    func matchingCommands(selection: [FileItem], currentDirectory: URL, isGitRepository: Bool) -> [UserCommand] {
        commands.filter { command in
            command.matches(selection: selection, isGitRepository: isGitRepository)
        }
    }

    func firstMatchingShortcut(
        for event: NSEvent,
        selection: () -> [FileItem],
        isGitRepository: @autoclosure () -> Bool
    ) -> (command: UserCommand, selection: [FileItem])? {
        // Ordinary navigation keys should never sort the entire selection.
        var snapshot: [FileItem]?
        for command in commands where command.shortcut?.matches(event) == true {
            let items = snapshot ?? selection()
            if command.matches(selection: items, isGitRepository: command.requireGit && isGitRepository()) {
                return (command, items)
            }
            snapshot = items
        }
        return nil
    }

    func dismissConfigurationError() {
        configurationError = nil
    }
}

enum UserCommandConfigurationLoader {
    static func load(fileManager: FileManager = .default) throws -> [UserCommand] {
        try parse(DesignConfigurationLoader.loadSource(fileManager: fileManager))
    }

    static func scriptsDirectory(fileManager: FileManager = .default) throws -> URL {
        let directory = DesignConfigurationLoader.configFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("scripts", isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    static func parse(_ source: String) throws -> [UserCommand] {
        var commands: [UserCommand] = []
        var section = ""
        var draft: UserCommandDraft?
        var commandIndex = 0
        var lineNumber = 0
        let lines = source.components(separatedBy: .newlines)

        func finishDraft() {
            guard let current = draft?.command else { return }
            commands.append(current)
        }

        while lineNumber < lines.count {
            let rawLine = lines[lineNumber]
            lineNumber += 1
            let strippedLine = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !strippedLine.isEmpty else { continue }

            if strippedLine == "[[commands]]" {
                finishDraft()
                commandIndex += 1
                draft = UserCommandDraft(commandIndex: commandIndex)
                section = "commands"
                continue
            }

            if strippedLine.hasPrefix("[") && strippedLine.hasSuffix("]") {
                finishDraft()
                draft = nil
                section = String(strippedLine.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            let parts = strippedLine.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                if section == "commands", let draft {
                    throw UserCommandConfigurationError.invalidCommand(
                        commandIndex: draft.commandIndex,
                        name: draft.name,
                        line: lineNumber,
                        message: UserCommandConfigurationError.invalidAssignment(line: lineNumber).commandContextMessage
                    )
                }
                throw UserCommandConfigurationError.invalidAssignment(line: lineNumber)
            }

            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)

            if section == "", key == "version" {
                let version = try parseInt(value, line: lineNumber)
                guard version == 1 else {
                    throw UserCommandConfigurationError.unsupportedVersion(version)
                }
                continue
            }

            guard section == "commands", draft != nil else { continue }

            do {
                let resolvedValue: String
                if value.hasPrefix("'''") {
                    resolvedValue = try parseMultilineLiteral(
                        initialValue: value,
                        lines: lines,
                        lineNumber: &lineNumber
                    )
                } else {
                    resolvedValue = value
                }
                try draft?.apply(key: key, value: resolvedValue, line: lineNumber)
            } catch let error as UserCommandConfigurationError {
                if let draft {
                    throw UserCommandConfigurationError.invalidCommand(
                        commandIndex: draft.commandIndex,
                        name: draft.name,
                        line: lineNumber,
                        message: error.commandContextMessage
                    )
                }
                throw error
            }
        }

        finishDraft()
        return commands
    }

    private static func parseMultilineLiteral(
        initialValue: String,
        lines: [String],
        lineNumber: inout Int
    ) throws -> String {
        let body = String(initialValue.dropFirst(3))
        if let closeRange = body.range(of: "'''") {
            return String(body[..<closeRange.lowerBound])
        }

        var result = body.isEmpty ? "" : body + "\n"
        while lineNumber < lines.count {
            let rawLine = lines[lineNumber]
            lineNumber += 1
            if let closeRange = rawLine.range(of: "'''") {
                result += rawLine[..<closeRange.lowerBound]
                return result
            }
            result += rawLine + "\n"
        }

        throw UserCommandConfigurationError.unterminatedLiteral(line: lineNumber)
    }

    private static func stripComment(from line: String) -> String {
        var isInString = false
        var previous: Character?

        for (index, character) in line.enumerated() {
            if character == "\"", previous != "\\" {
                isInString.toggle()
            }

            if character == "#", !isInString {
                return String(line.prefix(index))
            }

            previous = character
        }

        return line
    }

    fileprivate static func parseString(_ value: String, line: Int) throws -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 else {
            throw UserCommandConfigurationError.invalidString(line: line)
        }

        return String(value.dropFirst().dropLast())
    }

    fileprivate static func parseStringArray(_ value: String, line: Int) throws -> [String] {
        guard value.hasPrefix("["), value.hasSuffix("]") else {
            throw UserCommandConfigurationError.invalidString(line: line)
        }

        let body = value.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return [] }
        return try body.split(separator: ",", omittingEmptySubsequences: false).map { item in
            try parseString(item.trimmingCharacters(in: .whitespacesAndNewlines), line: line)
        }
    }

    fileprivate static func parseBool(_ value: String, line: Int) throws -> Bool {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true":
            return true
        case "false":
            return false
        default:
            throw UserCommandConfigurationError.invalidBool(line: line)
        }
    }

    private static func parseInt(_ value: String, line: Int) throws -> Int {
        guard let parsed = Int(value) else {
            throw UserCommandConfigurationError.invalidNumber(line: line)
        }
        return parsed
    }
}

private struct UserCommandDraft {
    let commandIndex: Int
    var name: String?
    var run: String?
    var extensions: Set<String> = []
    var target: UserCommand.Target = .any
    var selection: UserCommand.Selection = .any
    var requireGit = false
    var terminal = false
    var shortcut: ShortcutInfo?
    var shell: String?

    var command: UserCommand? {
        guard
            let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty,
            let run = run,
            !run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return UserCommand(
            name: name,
            run: run,
            extensions: extensions,
            target: target,
            selection: selection,
            requireGit: requireGit,
            terminal: terminal,
            shortcut: shortcut,
            shell: shell
        )
    }

    mutating func apply(key: String, value: String, line: Int) throws {
        switch key {
        case "name":
            name = try UserCommandConfigurationLoader.parseString(value, line: line)
        case "run":
            if value.hasPrefix("\"") {
                run = try UserCommandConfigurationLoader.parseString(value, line: line)
            } else {
                run = value
            }
        case "extensions":
            extensions = Set(try UserCommandConfigurationLoader.parseStringArray(value, line: line).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)).lowercased()
            })
        case "target":
            let rawValue = try UserCommandConfigurationLoader.parseString(value, line: line)
            guard let parsed = UserCommand.Target(rawValue: rawValue) else {
                throw UserCommandConfigurationError.invalidTarget(line: line)
            }
            target = parsed
        case "selection":
            let rawValue = try UserCommandConfigurationLoader.parseString(value, line: line)
            guard let parsed = UserCommand.Selection(rawValue: rawValue) else {
                throw UserCommandConfigurationError.invalidSelection(line: line)
            }
            selection = parsed
        case "requireGit":
            requireGit = try UserCommandConfigurationLoader.parseBool(value, line: line)
        case "terminal":
            terminal = try UserCommandConfigurationLoader.parseBool(value, line: line)
        case "shortcut":
            shortcut = try ShortcutConfigurationLoader.parseUserShortcut(
                try UserCommandConfigurationLoader.parseString(value, line: line),
                line: line
            )
        case "shell":
            shell = try UserCommandConfigurationLoader.parseString(value, line: line)
        default:
            break
        }
    }
}

enum UserCommandConfigurationError: LocalizedError {
    case invalidCommand(commandIndex: Int, name: String?, line: Int, message: String)
    case invalidAssignment(line: Int)
    case invalidString(line: Int)
    case invalidNumber(line: Int)
    case invalidBool(line: Int)
    case invalidTarget(line: Int)
    case invalidSelection(line: Int)
    case unterminatedLiteral(line: Int)
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case let .invalidCommand(commandIndex, name, line, message):
            let commandName = name.map { " \"\($0)\"" } ?? ""
            return "Invalid user command #\(commandIndex)\(commandName) at line \(line): \(message)"
        case let .invalidAssignment(line):
            return "Invalid command assignment at line \(line)."
        case let .invalidString(line):
            return "Invalid command string at line \(line)."
        case let .invalidNumber(line):
            return "Invalid command number at line \(line)."
        case let .invalidBool(line):
            return "Invalid command boolean at line \(line). Use true or false."
        case let .invalidTarget(line):
            return "Invalid command target at line \(line). Use \"file\", \"folder\", \"current\", or \"any\"."
        case let .invalidSelection(line):
            return "Invalid command selection at line \(line). Use \"single\", \"multiple\", or \"any\"."
        case let .unterminatedLiteral(line):
            return "Unterminated command script literal near line \(line)."
        case let .unsupportedVersion(version):
            return "Unsupported config version \(version)."
        }
    }

    fileprivate var commandContextMessage: String {
        switch self {
        case let .invalidCommand(_, _, _, message):
            return message
        case .invalidAssignment:
            return "Invalid command assignment."
        case .invalidString:
            return "Invalid command string."
        case .invalidNumber:
            return "Invalid command number."
        case .invalidBool:
            return "Invalid command boolean. Use true or false."
        case .invalidTarget:
            return "Invalid command target. Use \"file\", \"folder\", \"current\", or \"any\"."
        case .invalidSelection:
            return "Invalid command selection. Use \"single\", \"multiple\", or \"any\"."
        case .unterminatedLiteral:
            return "Unterminated command script literal."
        case let .unsupportedVersion(version):
            return "Unsupported config version \(version)."
        }
    }
}

@MainActor
final class UserCommandApprovalStore {
    enum ApprovalDuration {
        case session
        case persistent
    }

    static let shared = UserCommandApprovalStore()
    private let defaults: UserDefaults
    private let key = "approvedUserCommands.v1"
    private var sessionApprovals: [String: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isApproved(_ command: UserCommand, shellPath: String) -> Bool {
        let current = fingerprint(command, shellPath: shellPath)
        let persistent = approvals[command.name]
        let session = sessionApprovals[command.name]
        guard persistent == nil || persistent == current,
              session == nil || session == current else {
            var updated = approvals
            updated.removeValue(forKey: command.name)
            defaults.set(updated, forKey: key)
            sessionApprovals.removeValue(forKey: command.name)
            return false
        }
        return persistent != nil || session != nil
    }

    func approve(_ command: UserCommand, shellPath: String, duration: ApprovalDuration) {
        var updated = approvals
        updated.removeValue(forKey: command.name)
        sessionApprovals.removeValue(forKey: command.name)
        let current = fingerprint(command, shellPath: shellPath)
        switch duration {
        case .session:
            sessionApprovals[command.name] = current
        case .persistent:
            updated[command.name] = current
        }
        defaults.set(updated, forKey: key)
    }

    func retainApprovals(for commands: [UserCommand]) {
        let existing = approvals
        var retained: [String: String] = [:]
        var retainedSession: [String: String] = [:]
        for command in commands {
            guard let shellPath = try? UserCommandRunner.shellPath(for: command) else { continue }
            let current = fingerprint(command, shellPath: shellPath)
            if existing[command.name] == current { retained[command.name] = current }
            if sessionApprovals[command.name] == current { retainedSession[command.name] = current }
        }
        if retained != existing { defaults.set(retained, forKey: key) }
        sessionApprovals = retainedSession
    }

    func revokeAll() {
        defaults.removeObject(forKey: key)
        sessionApprovals.removeAll()
    }

    private var approvals: [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    private func fingerprint(_ command: UserCommand, shellPath: String) -> String {
        let fields = [command.name, command.run, shellPath, command.shell ?? "", command.target.rawValue,
                      command.selection.rawValue, String(command.requireGit), String(command.terminal),
                      command.shortcut?.displayString ?? "", String(command.extensions.count)] + command.extensions.sorted()
        var digest = SHA256()
        for field in fields {
            let bytes = Data(field.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { digest.update(bufferPointer: $0) }
            digest.update(data: bytes)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum UserCommandRunner {
    struct Invocation {
        let executableURL: URL
        let arguments: [String]
        let workingDirectory: URL
        let commandBody: String
    }

    @MainActor
    @discardableResult
    static func execute(
        _ command: UserCommand,
        selection: [FileItem],
        currentDirectory: URL,
        terminalModel: BuiltInTerminalModel?,
        approvalStore: UserCommandApprovalStore? = nil,
        onError: @escaping (Error) -> Void
    ) -> Bool {
        do {
            let scriptsDirectory = DesignConfigurationLoader.configFileURL()
                .deletingLastPathComponent().appendingPathComponent("scripts", isDirectory: true)
            let invocation = try invocation(
                for: command,
                selection: selection,
                currentDirectory: currentDirectory,
                scriptsDirectory: scriptsDirectory
            )
            let shellPath = invocation.executableURL.path
            let approvals = approvalStore ?? .shared
            if !approvals.isApproved(command, shellPath: shellPath) {
                guard let duration = requestApproval(command, shellPath: shellPath) else { return false }
                approvals.approve(command, shellPath: shellPath, duration: duration)
            }
            if command.run.contains("{scripts}") {
                _ = try UserCommandConfigurationLoader.scriptsDirectory()
            }
            let process = Process()
            process.executableURL = invocation.executableURL
            process.arguments = invocation.arguments
            process.currentDirectoryURL = invocation.workingDirectory
            // Preserve the command's regular environment for shell expansion,
            // but do not source shell startup files selected through env vars.
            let startupVariables: Set<String> = ["ENV", "BASH_ENV", "ZDOTDIR", "SHELLOPTS", "BASHOPTS"]
            process.environment = ProcessInfo.processInfo.environment.filter { !startupVariables.contains($0.key) }
            process.standardInput = FileHandle.nullDevice

            if command.terminal, let terminalModel {
                try executeCapturingOutput(
                    process,
                    command: command,
                    invocation: invocation,
                    terminalModel: terminalModel
                )
            } else {
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
            }
            return true
        } catch {
            onError(error)
            return false
        }
    }

    @MainActor
    private static func requestApproval(_ command: UserCommand, shellPath: String) -> UserCommandApprovalStore.ApprovalDuration? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Approve user command?")
        alert.informativeText = String(localized: "\(command.name) will run with your account's permissions using \(shellPath). Review the configured command before allowing it to run from menus or shortcuts.")
        alert.informativeText += "\n\n" + String(localized: "Both approval options expire if the command configuration changes or you revoke approval.")
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        let textView = NSTextView(frame: scrollView.bounds)
        textView.string = command.run
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isEditable = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        alert.accessoryView = scrollView
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Approve for This Launch"))
        alert.addButton(withTitle: String(localized: "Approve Across Launches"))
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .session
        case .alertThirdButtonReturn: return .persistent
        default: return nil
        }
    }

    @MainActor
    private static func executeCapturingOutput(
        _ process: Process,
        command: UserCommand,
        invocation: Invocation,
        terminalModel: BuiltInTerminalModel
    ) throws {
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        terminalModel.appendUserCommandOutput("$ \(command.name)\n# cwd: \(invocation.workingDirectory.path)\n")

        // Drain both streams completely. A short-lived process can terminate
        // before a readability callback runs, so clearing handlers at process
        // termination would discard its final output.
        DispatchQueue.global(qos: .utility).async {
            let output = outputPipe.fileHandleForReading
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                let text = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.sync {
                    terminalModel.appendUserCommandOutput(text)
                }
            }
            try? output.close()
            process.waitUntilExit()
            DispatchQueue.main.async {
                terminalModel.appendUserCommandOutput("\n")
            }
        }
    }

    static func shellPath(for command: UserCommand) throws -> String {
        let shell = command.shell ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard ["/bin/sh", "/bin/bash", "/bin/zsh"].contains(shell) else {
            throw UserCommandExecutionError.unsupportedShell
        }
        return shell
    }

    private static func invocation(
        for command: UserCommand,
        selection: [FileItem],
        currentDirectory: URL,
        scriptsDirectory: URL
    ) throws -> Invocation {
        let shellPath = try shellPath(for: command)
        let workingDirectory = workingDirectory(selection: selection, currentDirectory: currentDirectory)
        let firstURL = selection.first?.url ?? currentDirectory
        let firstDirectory = selection.first.map { $0.url.deletingLastPathComponent() } ?? currentDirectory
        let paths = selection.isEmpty ? [currentDirectory.path] : selection.map { $0.url.path }
        let values = [
            "{scripts}": [scriptsDirectory.path],
            "{paths}": paths,
            "{path}": [firstURL.path],
            "{cwd}": [currentDirectory.path],
            "{dir}": [firstDirectory.path],
            "{name}": [firstURL.lastPathComponent],
            "{stem}": [firstURL.deletingPathExtension().lastPathComponent],
            "{ext}": [firstURL.pathExtension]
        ]
        let compiled = try UserCommandTemplate.compile(command.run, values: values)
        let startupArguments: [String]
        switch shellPath {
        case "/bin/zsh": startupArguments = ["-f"]
        case "/bin/bash": startupArguments = ["--noprofile", "--norc"]
        default: startupArguments = []
        }
        // The shell accepts multi-line code directly with -c. Passing the
        // values after argv[0] avoids both script injection and temporary files.
        return Invocation(
            executableURL: URL(fileURLWithPath: shellPath),
            arguments: startupArguments + ["-c", compiled.body, "tfx-user-command"] + compiled.arguments,
            workingDirectory: workingDirectory,
            commandBody: compiled.body
        )
    }

    static func testInvocation(
        for command: UserCommand,
        selection: [FileItem],
        currentDirectory: URL,
        scriptsDirectory: URL
    ) throws -> Invocation {
        try invocation(
            for: command,
            selection: selection,
            currentDirectory: currentDirectory,
            scriptsDirectory: scriptsDirectory
        )
    }

    private static func workingDirectory(selection: [FileItem], currentDirectory: URL) -> URL {
        let directory = selection.first?.url.deletingLastPathComponent() ?? currentDirectory
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return directory
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }

}
#endif
