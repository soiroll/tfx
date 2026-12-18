#if os(macOS)
import Foundation
import Testing
@testable import tfx

struct DirectoryResourceLimitTests {
    @Test func shallowEnumerationIsBoundedAndCancellable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("file"))
        try Data().write(to: sub.appendingPathComponent("nested"))
        let entries = try FileBrowserDirectoryReader.boundedChildren(at: root, keys: [], options: [], limit: 2)
        #expect(Set(entries.map(\.lastPathComponent)) == ["sub", "file"])
        #expect(throws: Error.self) {
            try FileBrowserDirectoryReader.boundedChildren(at: root, keys: [], options: [], limit: 1)
        }
        #expect(throws: CancellationError.self) {
            try FileBrowserDirectoryReader.boundedChildren(at: root, keys: [], options: [], isCancelled: { true })
        }
    }
}
#endif
