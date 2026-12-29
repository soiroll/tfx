#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import tfx

struct FileOperationHistoryTests {
    private func fixture() throws -> (URL, URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("before.txt"), directory.appendingPathComponent("after.txt"))
    }

    @Test func undoRedoAndLogFailurePreserveOperationResult() throws {
        let (directory, source, destination) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("original".utf8).write(to: source)
        let stamp = try #require(SafeFileCopier.currentStamp(source))
        let parent = try #require(SafeFileCopier.currentStamp(directory))
        try SafeFileCopier.renameExclusive(source, destination)
        let receipt = try #require(FileOperationHistory.receipt(source: source, destination: destination,
            before: stamp, sourceParent: parent, destinationParent: parent))
        let history = FileOperationHistory()
        history.record([receipt], eligible: true)
        let undo = try history.apply(redo: false, writeLog: { _, _, _ in "test failure" })
        #expect(undo.logError == "test failure")
        #expect(try Data(contentsOf: source) == Data("original".utf8))
        _ = try history.apply(redo: true, writeLog: { _, _, _ in nil })
        #expect(try Data(contentsOf: destination) == Data("original".utf8))
    }

    @Test func batchPreflightConflictChangesNothing() throws {
        let (directory, source, destination) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var receipts: [FileOperationHistory.Receipt] = []
        for index in 0..<2 {
            let from = source.appendingPathExtension(String(index))
            let to = destination.appendingPathExtension(String(index))
            try Data("original".utf8).write(to: from)
            let stamp = try #require(SafeFileCopier.currentStamp(from))
            let parent = try #require(SafeFileCopier.currentStamp(directory))
            try SafeFileCopier.renameExclusive(from, to)
            receipts.append(try #require(FileOperationHistory.receipt(source: from, destination: to,
                before: stamp, sourceParent: parent, destinationParent: parent)))
        }
        try Data("conflict".utf8).write(to: receipts[1].source)
        let history = FileOperationHistory()
        history.record(receipts, eligible: true)
        #expect(throws: (any Error).self) { try history.apply(redo: false, writeLog: { _, _, _ in nil }) }
        #expect(!FileManager.default.fileExists(atPath: receipts[0].source.path))
        #expect(FileManager.default.fileExists(atPath: receipts[0].destination.path))
        #expect(throws: (any Error).self) { try history.apply(redo: false, writeLog: { _, _, _ in nil }) }
    }

    @Test func caseOnlyRenameRoundTrip() throws {
        let (directory, source, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("BEFORE.txt")
        try Data("case".utf8).write(to: source)
        let stamp = try #require(SafeFileCopier.currentStamp(source))
        let parent = try #require(SafeFileCopier.currentStamp(directory))
        try SafeFileCopier.renameExclusive(source, destination)
        let receipt = try #require(FileOperationHistory.receipt(source: source, destination: destination,
            before: stamp, sourceParent: parent, destinationParent: parent))
        let history = FileOperationHistory()
        history.record([receipt], eligible: true)
        _ = try history.apply(redo: false, writeLog: { _, _, _ in nil })
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains("before.txt"))
        _ = try history.apply(redo: true, writeLog: { _, _, _ in nil })
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains("BEFORE.txt"))
    }

    @Test func concurrentLogWritesRetainBoundAndDisabledLogPreservesBytes() throws {
        let (directory, _, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = FileOperationHistoryConfiguration()
        settings.limit = 7
        let activeSettings = settings
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            _ = FileOperationLog.write(kind: "move", items: [
                .init(source: String(index), requestedDestination: "target", actualDestination: "target", conflict: "none", result: "moved")
            ], result: "completed", directory: directory, settings: activeSettings)
        }
        let url = directory.appendingPathComponent("file-operations.json")
        let bytes = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try decoder.decode([FileOperationLog.Record].self, from: bytes)
        #expect(records.count == 7)
        #expect(Set(records.map(\.id)).count == 7)
        settings.enabled = false
        #expect(FileOperationLog.write(kind: "rename", items: [], result: "completed", directory: directory, settings: settings) == nil)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func historySettingsAreIndependentAndStrict() throws {
        let defaults = try FileOperationHistoryConfiguration.parse("")
        #expect(defaults.enabled && defaults.limit == 100)
        let settings = try FileOperationHistoryConfiguration.parse("[fileOperations.history]\nenabled = false\nlimit = 12")
        #expect(!settings.enabled && settings.limit == 12)
        #expect(throws: (any Error).self) { try FileOperationHistoryConfiguration.parse("[fileOperations.history]\nlimit = 0") }
    }
}
#endif
