#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import tfx

@Suite("AppLaunchArguments")
struct AppLaunchArgumentsTests {
    @Test
    func parsesStartupAndVisibilityOptions() {
        let parsed = AppLaunchArguments.parse(arguments: [
            "tfx",
            "-2",
            "-P",
            "-t",
        ])

        #expect(parsed.startupLayout == .split)
        #expect(parsed.previewVisible == false)
        #expect(parsed.terminalVisible == true)
    }

    @Test
    func lastStartupAndVisibilityOptionWins() {
        let parsed = AppLaunchArguments.parse(arguments: [
            "tfx",
            "--single",
            "--restore",
            "--preview",
            "--no-preview",
            "--terminal",
            "--no-terminal",
        ])

        #expect(parsed.startupLayout == .restore)
        #expect(parsed.previewVisible == false)
        #expect(parsed.terminalVisible == false)
    }

    @Test
    func newWindowIsRequestedByNewOrLayoutOptions() {
        #expect(!AppLaunchArguments.parse(arguments: ["tfx"]).requestsNewWindow)
        #expect(!AppLaunchArguments.parse(arguments: ["tfx", "/"]).requestsNewWindow)
        #expect(AppLaunchArguments.parse(arguments: ["tfx", "--new"]).requestsNewWindow)
        #expect(AppLaunchArguments.parse(arguments: ["tfx", "-2"]).requestsNewWindow)
        #expect(AppLaunchArguments.parse(arguments: ["tfx", "-P"]).requestsNewWindow)
        #expect(AppLaunchArguments.parse(arguments: ["tfx", "-t"]).requestsNewWindow)
        #expect(AppLaunchArguments.parse(arguments: ["tfx", "-g", "800x600"]).requestsNewWindow)
    }

    @Test
    @MainActor
    func hostForwardingFallsBackOutsideTfxTerminal() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

        #expect(!AppOpenDirectoryForwarding.forwardToHost(directory, environment: [:]))
        #expect(!AppOpenDirectoryForwarding.forwardToHost(directory, environment: ["TFX_PID": "not-a-pid"]))
        // Our own PID is never treated as the host.
        #expect(!AppOpenDirectoryForwarding.forwardToHost(
            directory,
            environment: ["TFX_PID": String(ProcessInfo.processInfo.processIdentifier)]
        ))
    }

    @Test
    func forwardedRequestsAreValidated() throws {
        let token = String(repeating: "a", count: AppOpenDirectoryForwarding.tokenLength)
        let wrongToken = String(repeating: "b", count: AppOpenDirectoryForwarding.tokenLength)
        let folder = FileManager.default.temporaryDirectory.standardizedFileURL
        let file = folder.appendingPathComponent("tfx-forward-\(UUID().uuidString).txt")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let request = try #require(AppOpenDirectoryForwarding.requestData(directory: folder, token: token))
        #expect(AppOpenDirectoryForwarding.requestedDirectory(from: request, token: token) == folder)
        #expect(AppOpenDirectoryForwarding.requestedDirectory(from: request, token: wrongToken) == nil)
        #expect(AppOpenDirectoryForwarding.requestedDirectory(from: Data(folder.path.utf8), token: token) == nil)

        // Even an authenticated request must name a real absolute directory.
        for path in [file.path, "/no/such/tfx/folder", "tmp", folder.path + "\0suffix"] {
            let data = Data((token + path).utf8)
            #expect(AppOpenDirectoryForwarding.requestedDirectory(from: data, token: token) == nil)
        }
        let invalidUTF8 = Data(token.utf8) + Data([0xff])
        #expect(AppOpenDirectoryForwarding.requestedDirectory(from: invalidUTF8, token: token) == nil)
        let tooLong = request + Data(repeating: 65, count: AppOpenDirectoryForwarding.maxPathBytes)
        #expect(AppOpenDirectoryForwarding.requestedDirectory(from: tooLong, token: token) == nil)
    }

    @Test
    @MainActor
    func privateForwardingTransportAuthenticatesRequestsAndPeer() throws {
        let environment = AppOpenDirectoryForwarding.terminalEnvironment()
        let socket = try #require(environment[AppOpenDirectoryForwarding.socketEnvironmentKey])
        let token = try #require(environment[AppOpenDirectoryForwarding.tokenEnvironmentKey])
        let pid = ProcessInfo.processInfo.processIdentifier
        let directory = FileManager.default.temporaryDirectory

        let attributes = try FileManager.default.attributesOfItem(
            atPath: URL(fileURLWithPath: socket).deletingLastPathComponent().path
        )
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        #expect(!AppOpenDirectoryForwarding.sendRequest(
            directory: directory, to: socket, token: token, hostPID: pid + 1
        ))
        #expect(!AppOpenDirectoryForwarding.sendRequest(
            directory: directory, to: socket,
            token: String(repeating: token.first == "a" ? "b" : "a", count: token.count),
            hostPID: pid
        ))
        #expect(AppOpenDirectoryForwarding.sendRequest(
            directory: directory, to: socket, token: token, hostPID: pid
        ))
    }

    @Test
    @MainActor
    func openDocumentsEventYieldsFileURLs() {
        func event(with directObject: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass),
                eventID: AEEventID(kAEOpenDocuments),
                targetDescriptor: nil,
                returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID)
            )
            event.setParam(directObject, forKeyword: keyDirectObject)
            return event
        }
        let first = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let second = URL(fileURLWithPath: "/usr", isDirectory: true)

        let single = AppOpenDirectoryDelegate.fileURLs(in: event(with: NSAppleEventDescriptor(fileURL: first)))
        #expect(single.map(\.path) == [first.path])

        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(fileURL: first), at: 1)
        list.insert(NSAppleEventDescriptor(fileURL: second), at: 2)
        #expect(AppOpenDirectoryDelegate.fileURLs(in: event(with: list)).map(\.path) == [first.path, second.path])
    }

    @Test
    func parsesVersionOption() {
        let parsed = AppLaunchArguments.parse(arguments: ["tfx", "-v"])

        #expect(parsed.shouldPrintVersion)
    }

    @Test
    func parsesHelpOption() {
        let parsed = AppLaunchArguments.parse(arguments: ["tfx", "-h"])

        #expect(parsed.shouldPrintHelp)
        #expect(AppLaunchArguments.helpText.contains("--help"))
        #expect(AppLaunchArguments.helpText.contains("--version"))
    }

    @Test
    func parsesFirstValidDirectory() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let parsed = AppLaunchArguments.parse(arguments: [
            "tfx",
            "--split",
            "/definitely/missing",
            temporaryDirectory.path,
        ])

        #expect(parsed.initialDirectory == temporaryDirectory.standardizedFileURL)
    }
}
#endif
