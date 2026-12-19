#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("UserCommandConfiguration")
struct UserCommandConfigurationTests {
    @Test
    func commandErrorsIncludeCommandIndexAndName() throws {
        do {
            _ = try UserCommandConfigurationLoader.parse("""
            version = 1

            [[commands]]
            name = "Build Project"
            run = "swift build"
            target = "project"
            """)
            Issue.record("Expected command configuration error")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("Invalid user command #1 \"Build Project\""))
            #expect(message.contains("line 6"))
            #expect(message.contains("Invalid command target"))
        }
    }

    @Test
    func commandErrorsIncludeCommandIndexBeforeNameIsKnown() throws {
        do {
            _ = try UserCommandConfigurationLoader.parse("""
            version = 1

            [[commands]]
            name = Build Project
            run = "swift build"
            """)
            Issue.record("Expected command configuration error")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("Invalid user command #1"))
            #expect(message.contains("line 4"))
            #expect(message.contains("Invalid command string"))
        }
    }

    @Test
    func currentTargetMatchesEmptySelectionForEmptyAreaMenu() throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "git status"
        run = "git -C {cwd} status"
        target = "current"
        selection = "single"
        """)

        let command = try #require(commands.first)

        #expect(command.matches(selection: [], isGitRepository: false))
    }

    @Test
    func currentTargetInvocationUsesCurrentDirectoryWithoutSelection() throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "pwd"
        run = "printf {path}; printf {dir}; printf {cwd}"
        target = "current"
        """)

        let command = try #require(commands.first)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
        let scriptsDirectory = directory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let invocation = try UserCommandRunner.testInvocation(
            for: command,
            selection: [],
            currentDirectory: directory,
            scriptsDirectory: scriptsDirectory
        )

        #expect(invocation.workingDirectory.path == directory.path)
        #expect(invocation.commandBody == "printf \"${1}\"; printf \"${2}\"; printf \"${3}\"")
        #expect(Array(invocation.arguments.suffix(3)) == Array(repeating: directory.path, count: 3))
    }

    @Test
    func folderTargetCanMatchExtensionFilter() throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "swift run"
        run = '''
        cd {dir}
        swift run
        '''
        extensions = ["xcodeproj"]
        target = "folder"
        terminal = true
        """)

        let command = try #require(commands.first)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("App.xcodeproj", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }
        let item = FileItem(url: directory)

        #expect(command.matches(selection: [item], isGitRepository: false))
    }

    @Test
    func dirTokenUsesSelectedItemParentDirectory() throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "swift run"
        run = '''
        cd {dir}
        swift run
        '''
        extensions = ["xcodeproj"]
        target = "folder"
        terminal = true
        """)

        let command = try #require(commands.first)
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
        let project = parent.appendingPathComponent("App.xcodeproj", isDirectory: true)
        let scriptsDirectory = parent.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: parent)
        }

        let invocation = try UserCommandRunner.testInvocation(
            for: command,
            selection: [FileItem(url: project)],
            currentDirectory: parent,
            scriptsDirectory: scriptsDirectory
        )

        #expect(invocation.workingDirectory.path == parent.path)
        #expect(invocation.commandBody.contains("cd \"${1}\""))
        #expect(invocation.arguments.last == parent.path)
        #expect(invocation.commandBody.contains("swift run"))
    }

    @Test
    func nameTokenUsesSelectedFolderNameForFolderSelection() throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "swift run"
        run = '''
        cd {dir}
        cd {name}
        swift run
        '''
        extensions = ["xcodeproj"]
        target = "folder"
        terminal = true
        """)

        let command = try #require(commands.first)
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
        let project = parent.appendingPathComponent("App.xcodeproj", isDirectory: true)
        let scriptsDirectory = parent.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: parent)
        }

        let invocation = try UserCommandRunner.testInvocation(
            for: command,
            selection: [FileItem(url: project)],
            currentDirectory: parent,
            scriptsDirectory: scriptsDirectory
        )

        #expect(invocation.commandBody.contains("cd \"${2}\""))
        #expect(invocation.arguments.last == "App.xcodeproj")
    }

    @Test
    func templateKeepsPathDataAndEnvironmentExpansionSeparate() throws {
        let paths = ["/tmp/one'{cwd}", "/tmp/two$(touch marker)\nthird"]
        let compiled = try UserCommandTemplate.compile(
            #"printf '%s\n' {paths}; project={name}; printf '%s' "$HOME" "${HOME}" "$project""#,
            values: ["{paths}": paths, "{name}": ["{path}'"]]
        )
        #expect(compiled.arguments == paths + ["{path}'"])
        #expect(compiled.body == #"printf '%s\n' "${1}" "${2}"; project="${3}"; printf '%s' "$HOME" "${HOME}" "$project""#)
    }

    @Test
    func shellReceivesUntrustedPathsAsLiteralArguments() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = ["'$(touch injected) {cwd}", "two spaces\nnew line"]
        let compiled = try UserCommandTemplate.compile(#"printf '%s\0' {paths}"#,
                                                       values: ["{paths}": paths])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", compiled.body, "tfx-user-command"] + compiled.arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(output == Data((paths.joined(separator: "\0") + "\0").utf8))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("injected").path))
    }

    @Test(arguments: ["echo '{path}'", "echo \"{path}\"", "echo \\{path}", "echo pre{path}",
                      "echo $(echo {path})", "echo $(( {path} ))", "echo $[ {path} ]", "v={path}; echo $\\\n[ v ]",
                      "v={path}; echo $((v))", "v={path}; ((v))", "cat <<EOF\n{path}\nEOF",
                      "cat <<EOF\nhello\nEOF\necho {path}", "echo `echo {path}`"])
    func unsafeTemplateContextsFailClosed(source: String) {
        #expect(throws: UserCommandExecutionError.self) {
            try UserCommandTemplate.compile(source, values: ["{path}": ["a'b"]])
        }
    }

    @Test
    @MainActor
    func commandChangesAndRevocationRequireApproval() throws {
        let suiteName = "tfx-command-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let approvals = UserCommandApprovalStore(defaults: defaults)
        var command = UserCommand(name: "Example", run: "echo hello", shell: "/bin/sh")
        #expect(!approvals.isApproved(command, shellPath: "/bin/sh"))
        approvals.approve(command, shellPath: "/bin/sh", duration: .persistent)
        #expect(UserCommandApprovalStore(defaults: defaults).isApproved(command, shellPath: "/bin/sh"))
        #expect(!approvals.isApproved(command, shellPath: "/bin/zsh"))
        #expect(!approvals.isApproved(command, shellPath: "/bin/sh"))
        approvals.approve(command, shellPath: "/bin/sh", duration: .persistent)
        command.run = "echo changed"
        #expect(!approvals.isApproved(command, shellPath: "/bin/sh"))
        approvals.retainApprovals(for: [command])
        command.run = "echo hello"
        #expect(!approvals.isApproved(command, shellPath: "/bin/sh"))
        approvals.approve(command, shellPath: "/bin/sh", duration: .persistent)
        approvals.revokeAll()
        #expect(!approvals.isApproved(command, shellPath: "/bin/sh"))
    }

    @Test
    @MainActor
    func sessionCommandApprovalExpiresAndIsRevokedOnConfigurationChanges() throws {
        let suiteName = "tfx-command-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let approvals = UserCommandApprovalStore(defaults: defaults)
        let original = UserCommand(name: "Example", run: "echo hello", shell: "/bin/sh")
        var changed = original
        changed.run = "echo changed"

        approvals.approve(original, shellPath: "/bin/sh", duration: .persistent)
        approvals.approve(original, shellPath: "/bin/sh", duration: .session)
        #expect(approvals.isApproved(original, shellPath: "/bin/sh"))
        #expect(!UserCommandApprovalStore(defaults: defaults).isApproved(original, shellPath: "/bin/sh"))
        approvals.retainApprovals(for: [original])
        #expect(approvals.isApproved(original, shellPath: "/bin/sh"))
        approvals.retainApprovals(for: [changed])
        #expect(!approvals.isApproved(original, shellPath: "/bin/sh"))
        approvals.approve(original, shellPath: "/bin/sh", duration: .session)
        #expect(!approvals.isApproved(changed, shellPath: "/bin/sh"))
        #expect(!approvals.isApproved(original, shellPath: "/bin/sh"))
        approvals.approve(original, shellPath: "/bin/sh", duration: .session)
        approvals.revokeAll()
        #expect(!approvals.isApproved(original, shellPath: "/bin/sh"))
    }

    @Test
    @MainActor
    func terminalCommandStreamsOutputWithoutWritingToInteractiveShell() async throws {
        let commands = try UserCommandConfigurationLoader.parse("""
        version = 1

        [[commands]]
        name = "echo"
        run = "printf user_command_output"
        target = "current"
        terminal = true
        """)

        let command = try #require(commands.first)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let suiteName = "tfx-command-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let approvals = UserCommandApprovalStore(defaults: defaults)
        approvals.approve(command, shellPath: try UserCommandRunner.shellPath(for: command), duration: .persistent)
        let terminalModel = BuiltInTerminalModel(currentDirectory: directory, shellPath: "/bin/sh")
        UserCommandRunner.execute(
            command,
            selection: [],
            currentDirectory: directory,
            terminalModel: terminalModel,
            approvalStore: approvals,
            onError: { error in
                Issue.record("Unexpected command error: \(error)")
            }
        )

        for _ in 0..<100 where !terminalModel.commandOutputTranscript.contains("user_command_output") {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(terminalModel.activeTab == .output)
        #expect(terminalModel.commandOutputTranscript.contains("user_command_output"))
        #expect(!terminalModel.transcript.contains("user_command_output"))
    }
}
#endif
