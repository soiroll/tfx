#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("GitStatusParser")
struct GitStatusParserTests {
    private let root = URL(fileURLWithPath: "/tmp/tfx-parser")

    private func parse(_ text: String) -> GitRepositoryStatus? {
        GitStatusReader.parsePorcelainV2(
            data: Data(text.utf8), root: root,
            lookupDirectory: root, canonicalLookupDirectory: root
        )
    }

    @Test
    func recordsPreservePathsAndSkipRenameOriginal() throws {
        let status = try #require(parse(
            "# branch.head main\0# branch.oid abcdef12345\0"
            + "1 .M N... 100644 100644 100644 aaa bbb 日本語 file\n.txt\0"
            + "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt\0"
            + "? must not become untracked\0"
            + "u UU N... 100644 100644 100644 100644 aaa bbb ccc conflict.txt\0"
            + "? untracked file.txt\0! ignored.txt\0"
        ))
        #expect(status.branch == "main")
        #expect(status.detachedHeadShortSHA == nil)
        #expect(status.fileStatus[root.appendingPathComponent("日本語 file\n.txt").path] == .modified)
        #expect(status.fileStatus[root.appendingPathComponent("new name.txt").path] == .renamed)
        #expect(status.fileStatus[root.appendingPathComponent("conflict.txt").path] == .conflicted)
        #expect(status.fileStatus[root.appendingPathComponent("untracked file.txt").path] == .untracked)
        #expect(status.fileStatus.count == 5)
    }

    @Test
    func malformedRenameStillConsumesOriginalAndDetachedHeadIsRetained() throws {
        let status = try #require(parse(
            "# branch.head (detached)\0# branch.oid abcdef12345\0"
            + "2 malformed\0? original.txt\0? actual.txt\0"
        ))
        #expect(status.branch == nil)
        #expect(status.detachedHeadShortSHA == "abcdef1")
        #expect(status.fileStatus.count == 1)
        #expect(status.fileStatus[root.appendingPathComponent("actual.txt").path] == .untracked)
    }

    @Test
    func invalidUTF8RetainsEmptyStatusAndCancellationDiscardsResult() throws {
        let invalid = GitStatusReader.parsePorcelainV2(
            data: Data([63, 32, 255, 0]), root: root,
            lookupDirectory: root, canonicalLookupDirectory: root
        )
        #expect(try #require(invalid).fileStatus.isEmpty)
        let cancellation = GitStatusCancellation()
        cancellation.cancel()
        #expect(GitStatusReader.parsePorcelainV2(
            data: Data("? file.txt\0".utf8), root: root,
            lookupDirectory: root, canonicalLookupDirectory: root,
            cancellation: cancellation
        ) == nil)
    }
}
#endif
