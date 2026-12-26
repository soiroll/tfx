#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("Git status subprocess", .serialized)
nonisolated struct GitStatusProcessTests {
    @Test
    func readsOutputOnlyFromSuccessfulExit() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ok = try startShell("printf '? example\\000'", in: directory)
        let result = ok.readOutput(deadline: .now() + .seconds(3), cancellation: nil)
        #expect(result == Data("? example\0".utf8))

        let failed = try startShell("printf '? example\\000'; exit 1", in: directory)
        #expect(failed.readOutput(deadline: .now() + .seconds(3), cancellation: nil) == nil)
    }

    @Test
    func cancellationCleansChildHoldingStdoutAfterLeaderExit() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = try startShell(
            """
            (printf ready > ready; /bin/sleep 2; printf survived > survived) &
            exit 0
            """,
            in: directory
        )
        let cancellation = GitStatusCancellation()
        let ready = directory.appendingPathComponent("ready")
        let setupDeadline = DispatchTime.now() + .seconds(1)
        while !FileManager.default.fileExists(atPath: ready.path), DispatchTime.now() < setupDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try #require(FileManager.default.fileExists(atPath: ready.path))

        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) {
            cancellation.cancel()
        }
        let deadline = DispatchTime.now() + .seconds(1)
        #expect(process.readOutput(deadline: deadline, cancellation: cancellation) == nil)
        #expect(cancellation.isCancelled)
        #expect(DispatchTime.now() < deadline)

        // The descendant would write the marker if only the leader had been
        // stopped. Its inherited stdout keeps the pipe open after that exit.
        Thread.sleep(forTimeInterval: 2.1)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("survived").path))
    }

    @Test
    func successfulLeaderExitAlsoCleansDescendants() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = try startShell(
            """
            (/bin/sleep 1; printf survived > survived) >/dev/null 2>&1 &
            printf '? example\\000'
            """,
            in: directory
        )
        #expect(process.readOutput(deadline: .now() + .seconds(3), cancellation: nil) == Data("? example\0".utf8))
        Thread.sleep(forTimeInterval: 1.1)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("survived").path))
    }

    private func startShell(_ command: String, in directory: URL) throws -> GitStatusProcess {
        try GitStatusProcess.start(executable: URL(fileURLWithPath: "/bin/sh"),
                                   arguments: ["-c", command],
                                   environment: ["PATH": "/dev/null", "HOME": "/dev/null", "LC_ALL": "C"],
                                   directory: directory)
    }

    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-git-process-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
#endif
