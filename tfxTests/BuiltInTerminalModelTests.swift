#if os(macOS)
import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import tfx

@Suite("BuiltInTerminalModel")
@MainActor
struct BuiltInTerminalModelTests {
    @Test
    func terminalReplayIsBoundedWhileLiveOutputKeepsWholeChunk() {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        let message = String(repeating: "日本語\n", count: 60_000)
        var chunk = ""
        let subscription = model.terminalOutput.sink { chunk = $0 }
        defer { subscription.cancel() }

        model.reportStartupError(message)

        #expect(chunk == "Terminal startup error: \(message)\n")
        #expect(model.rawTerminalTranscript.utf8.count <= 512 * 1024)
        #expect(chunk.hasSuffix(model.rawTerminalTranscript))
        #expect(!model.rawTerminalTranscript.contains("�"))
    }

    @Test
    func terminalOutputStreamsLiveChunksAndKeepsReplaySeparate() {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        model.reportStartupError("early")
        var changes = 0
        var chunks: [String] = []
        let observation = model.objectWillChange.sink { changes += 1 }
        let subscription = model.terminalOutput.sink { chunk in
            if chunks.isEmpty {
                // reportStartupError publishes isRunning only after sending the chunk.
                #expect(changes == 0)
            }
            chunks.append(chunk)
        }
        defer {
            subscription.cancel()
            observation.cancel()
        }
        #expect(chunks.isEmpty)
        let repeated = "Terminal startup error: 同じ\n"
        model.reportStartupError("同じ")
        model.reportStartupError("同じ")
        #expect(chunks == [repeated, repeated])
        #expect(model.rawTerminalTranscript == "Terminal startup error: early\n" + repeated + repeated)

        model.commandText = "exit"
        model.submitCommand()
        #expect(model.rawTerminalTranscript.isEmpty)
        model.reportStartupError("later")
        #expect(chunks == [repeated, repeated, "Terminal startup error: later\n"])
        #expect(model.rawTerminalTranscript == "Terminal startup error: later\n")
    }

    @Test
    func terminalDocumentAllowsInitialBridgeHandshake() async throws {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"), shellPath: "/bin/sh")
        let focus = FocusState<Bool>()
        let coordinator = XtermTerminalWebView.Coordinator(
            model: model,
            isInputFocused: focus.projectedValue,
            isPathDropTarget: .constant(false),
            activate: {}
        )
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(
            TerminalDocumentHandler(html: XtermTerminalWebView.htmlDocument(theme: .default, design: .default)),
            forURLScheme: TerminalDocumentHandler.scheme
        )
        let names = ["terminalReady", "terminalInput", "terminalFocus", "terminalResize", "terminalError"]
        for name in names { configuration.userContentController.add(coordinator, name: name) }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
        coordinator.webView = webView
        webView.navigationDelegate = coordinator
        defer {
            model.close()
            for name in names { configuration.userContentController.removeScriptMessageHandler(forName: name) }
            webView.stopLoading()
        }

        webView.load(URLRequest(url: TerminalDocumentHandler.url))
        for _ in 0..<80 where !model.isRunning {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(model.isRunning, "Terminal transcript: \(model.transcript)")

        // A later navigation away from the local page is rejected.
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        try await Task.sleep(for: .milliseconds(100))
        #expect(webView.url == TerminalDocumentHandler.url)
    }

    @Test
    func shellQuotedPathEscapesSingleQuotes() {
        #expect(BuiltInTerminalModel.shellQuotedPath("/tmp/has space/it's.txt") == "'/tmp/has space/it'\\''s.txt'")
    }

    @Test
    func insertPathsTypesQuotedArgumentsWithoutSubmitting() async throws {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            shellPath: "/bin/sh"
        )
        defer { model.close() }
        model.open()
        model.sendText("printf 'ready-drop-test\\n'; IFS= read -r value; printf 'received:<%s>\\n' \"$value\"\n")
        for _ in 0..<50 where !model.transcript.contains("ready-drop-test\n") {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.transcript.contains("ready-drop-test\n"))

        let paths = [
            URL(fileURLWithPath: "/tmp/a file.txt"),
            URL(fileURLWithPath: "/tmp/it's.txt")
        ]
        let clipboardGeneration = NSPasteboard.general.changeCount
        model.insertPaths(paths)

        #expect(model.pathDropStatus == .inserted)
        #expect(NSPasteboard.general.changeCount == clipboardGeneration)
        let expected = "received:<'/tmp/a file.txt' '/tmp/it'\\''s.txt'>"
        try await Task.sleep(for: .milliseconds(100))
        #expect(!model.transcript.contains(expected))
        model.sendText("\n")
        for _ in 0..<50 where !model.transcript.contains(expected) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.transcript.contains(expected))
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test(arguments: ["\0", "\n", "\r", "\t", "\u{1B}", "\u{7F}", "\u{85}"])
    func rejectsBatchContainingControlCharacter(control: String) {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        let clipboardGeneration = NSPasteboard.general.changeCount
        model.insertPaths([
            URL(fileURLWithPath: "/tmp/safe"),
            URL(fileURLWithPath: "/tmp/unsafe\(control)name")
        ])

        #expect(model.pathDropStatus == .invalid)
        #expect(!model.isRunning)
        #expect(NSPasteboard.general.changeCount == clipboardGeneration)
    }

    @Test(arguments: [5_100, 10_500])
    func transcriptKeepsCursorRelativeToRetainedRowsAfterTrimming(lineCount: Int) {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        model.reportStartupError(String(repeating: "old\n", count: lineCount))
        model.reportStartupError("\u{001B}[1;1Hretained")

        let rows = model.transcript.components(separatedBy: "\n")
        #expect(rows.count == 5_000)
        #expect(rows.first == "retained")
        // reportStartupError writes its prefix on the last row before CSI moves home.
        #expect(rows.last == "Terminal startup error: ")
        #expect(model.displayTranscript.hasPrefix("retained\n▌"))

        model.reportStartupError("\u{001B}[2Jreset")
        #expect(model.transcript == "reset\n")
    }

    @Test
    func largeCursorMovesKeepScrollbackBoundedWithinOneOutputBatch() {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        let movement = String(repeating: "\u{1B}[10000B", count: 20_000)
        model.reportStartupError("\r" + movement + "\u{1B}[1;1Hfirst retained")

        let rows = model.transcript.components(separatedBy: "\n")
        #expect(rows.count == 5_000)
        #expect(rows.first == "first retained")
        #expect(model.displayTranscript.hasPrefix("first retained\n▌"))
    }

    @Test
    func backlogMarkerCancelsIncompleteEscapeSequences() {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        for sequence in ["\u{1B}]", "\u{1B}[", "\u{1B}"] {
            model.reportStartupError(sequence + "\u{18}\r\n[Terminal output discarded]\r\n")
            #expect(model.transcript.contains("[Terminal output discarded]"))
            model.reportStartupError("\u{1B}[2J")
            #expect(model.transcript == "\n")
        }
    }

    @Test
    func submitCommandStreamsPTYOutput() async throws {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            shellPath: "/bin/sh"
        )
        model.commandText = "printf tfx_pty_ok"

        model.submitCommand()

        for _ in 0..<50 where !model.transcript.contains("tfx_pty_ok") {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(model.transcript.contains("tfx_pty_ok"))
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test
    func shellExportsHostCapabilityForForwarding() async throws {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            shellPath: "/bin/sh"
        )
        let expected = "tfx_host_pid=\(ProcessInfo.processInfo.processIdentifier) term=xterm-256color color=truecolor token_length=64 socket=present"
        model.commandText = "printf 'tfx_host_pid=%s term=%s color=%s token_length=%s socket=%s' \"$TFX_PID\" \"$TERM\" \"$COLORTERM\" \"${#TFX_HOST_TOKEN}\" \"$(test -S \"$TFX_HOST_SOCKET\" && printf present)\""

        model.submitCommand()

        for _ in 0..<50 where !model.transcript.contains(expected) {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(model.transcript.contains(expected))
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test
    func submitCommandHidesANSIControlSequences() async throws {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            shellPath: "/bin/sh"
        )
        model.commandText = "printf '\\033[31mred\\033[0m'"

        model.submitCommand()

        for _ in 0..<50 where !model.transcript.contains("red") {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(model.transcript.contains("red"))
        #expect(!model.transcript.contains("\u{001B}"))
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test
    func droppedCommandDoesNotWriteToRunningPTY() async throws {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: "/tmp"),
            shellPath: "/bin/sh"
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.open()
        model.sendText("printf 'waiting_for_input\\n'; IFS= read -r value; printf 'received:%s\\n' \"$value\"\n")

        for _ in 0..<50 where !model.transcript.contains("waiting_for_input\n") {
            try await Task.sleep(for: .milliseconds(50))
        }

        let argument = URL(fileURLWithPath: "/tmp/a file.txt")
        model.copyDroppedCommand([URL(fileURLWithPath: "/tmp/program"), argument], pasteboard: pasteboard)
        #expect(model.pathDropStatus == .commandCopied)
        model.sendText("explicit-input\n")

        for _ in 0..<50 where !model.transcript.contains("received:explicit-input") {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(pasteboard.string(forType: .string) == "'/tmp/program' '/tmp/a file.txt'")
        #expect(!model.transcript.contains("/tmp/a file.txt"))
        #expect(model.transcript.contains("received:explicit-input"))
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test
    func terminalInputCDUpdatesCurrentDirectory() {
        let initialDirectory = URL(fileURLWithPath: NSHomeDirectory())
        let targetDirectory = URL(fileURLWithPath: "/tmp").standardizedFileURL
        let model = BuiltInTerminalModel(
            currentDirectory: initialDirectory,
            shellPath: "/bin/sh"
        )

        model.sendTerminalInput("cd /tmp\r")

        #expect(model.currentDirectory == targetDirectory)
        model.commandText = "exit"
        model.submitCommand()
    }

    @Test
    func oversizedInputIsRejectedWithoutRecordingCD() {
        let initialDirectory = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        let model = BuiltInTerminalModel(currentDirectory: initialDirectory, shellPath: "/bin/sh")
        defer { model.close() }

        model.sendTerminalInput("cd /tmp\r" + String(repeating: "x", count: 1024 * 1024))

        #expect(model.inputError?.contains("rejected") == true)
        #expect(model.currentDirectory == initialDirectory)
    }

    @Test
    func bufferedInputPreservesOrderAcrossPartialWrites() async throws {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"), shellPath: "/bin/sh")
        defer { model.close() }
        model.sendText("stty -icanon -echo; printf '\n%s\n' 'ready_'terminal; head -c 65536 | tail -c 8; stty sane\n")
        for _ in 0..<100 where !model.transcript.contains("\nready_terminal\n") {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.transcript.contains("\nready_terminal\n"))

        model.sendTerminalInput(String(repeating: "a", count: 32768))
        model.sendTerminalInput(String(repeating: "b", count: 32760) + "tail_END")
        for _ in 0..<100 where !model.transcript.contains("tail_END") {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(model.transcript.contains("tail_END"))
        #expect(model.inputError == nil)
    }

    @Test
    func closingAndReopeningDoesNotDeliverOldSessionExit() async throws {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"), shellPath: "/bin/sh")
        defer { model.close() }
        let initialRequestID = model.terminalExitRequestID
        model.open()
        model.close()
        model.sendText("printf '%s%s' 'new_' 'session'\n")

        for _ in 0..<100 where !model.transcript.contains("new_session") {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.isRunning)
        #expect(model.terminalExitRequestID == initialRequestID)
        #expect(model.transcript.contains("new_session"))
    }

    @Test
    func closeAllowsFollowingDirectoryBeforeReopen() {
        let model = BuiltInTerminalModel(
            currentDirectory: URL(fileURLWithPath: NSHomeDirectory()),
            shellPath: "/bin/sh"
        )
        let targetDirectory = URL(fileURLWithPath: "/tmp").standardizedFileURL

        model.open()
        model.close()
        model.followDirectory(targetDirectory)

        #expect(model.currentDirectory == targetDirectory)
    }

    @Test
    func exitCommandRequestsPaneClose() {
        let model = BuiltInTerminalModel(currentDirectory: URL(fileURLWithPath: "/tmp"))
        let initialRequestID = model.terminalExitRequestID
        model.commandText = "exit"

        model.submitCommand()

        #expect(model.terminalExitRequestID != initialRequestID)
    }

    @Test(arguments: ["exit", " logout ", "cd /tmp", "exit now"])
    func exitCommandRecognition(command: String) {
        let expected = command.trimmingCharacters(in: .whitespacesAndNewlines) == "exit"
            || command.trimmingCharacters(in: .whitespacesAndNewlines) == "logout"
        #expect(BuiltInTerminalModel.isExitCommand(command) == expected)
    }
}
#endif
