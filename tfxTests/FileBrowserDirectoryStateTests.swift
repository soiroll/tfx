#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("FileBrowserDirectoryState")
struct FileBrowserDirectoryStateTests {
    private let directory = URL(fileURLWithPath: "/tmp/tfx-test").standardizedFileURL

    private func makeItem(_ name: String) -> FileItem {
        FileItem(url: directory.appendingPathComponent(name))
    }

    @Test
    func itemLookupKeysOnStandardizedURL() {
        let a = makeItem("a.txt")
        let b = makeItem("b.txt")

        let lookup = FileBrowserDirectoryState.itemLookup(for: [a, b])
        #expect(lookup[a.id.standardizedFileURL]?.url == a.url)
        #expect(lookup[b.id.standardizedFileURL]?.url == b.url)
    }

    @Test
    func visibleItemIndexLookupReflectsOrder() {
        let items = ["a", "b", "c"].map { makeItem("\($0).txt") }
        let lookup = FileBrowserDirectoryState.visibleItemIndexLookup(for: items)
        #expect(lookup[items[0].id.standardizedFileURL] == 0)
        #expect(lookup[items[1].id.standardizedFileURL] == 1)
        #expect(lookup[items[2].id.standardizedFileURL] == 2)
    }

    @Test
    func selectedItemsAreSortedByPath() {
        let a = makeItem("a.txt")
        let b = makeItem("b.txt")
        let c = makeItem("c.txt")
        let lookup = FileBrowserDirectoryState.itemLookup(for: [a, b, c])

        let result = FileBrowserDirectoryState.selectedItems(
            from: [c.id, a.id],
            lookup: lookup
        )

        let names = result.map(\.name)
        #expect(names == ["a.txt", "c.txt"])
    }

    @Test
    func selectedVisibleItemsRespectVisibilityAndOrder() {
        let items = ["b", "a", "c"].map { makeItem("\($0).txt") }
        let allLookup = FileBrowserDirectoryState.itemLookup(for: items)
        let visibleItems = Array(items.prefix(2))
        let visibleLookup = FileBrowserDirectoryState.visibleItemIndexLookup(for: visibleItems)

        let result = FileBrowserDirectoryState.selectedVisibleItems(
            selectedItemIDs: [items[0].id, items[1].id, items[2].id],
            visibleItems: visibleItems,
            allItemLookup: allLookup,
            visibleItemIndexLookup: visibleLookup
        )

        let names = result.map(\.name)
        #expect(names == ["b.txt", "a.txt"])
    }

    @Test
    func sparseVisibleSelectionPreservesDisplayOrder() {
        let items = ["e", "d", "c", "b", "a"].map { makeItem("\($0).txt") }
        let result = FileBrowserDirectoryState.selectedVisibleItems(
            selectedItemIDs: [items[4].id, items[1].id],
            visibleItems: items,
            allItemLookup: FileBrowserDirectoryState.itemLookup(for: items),
            visibleItemIndexLookup: FileBrowserDirectoryState.visibleItemIndexLookup(for: items)
        )

        #expect(result.map(\.name) == ["d.txt", "a.txt"])
    }

    @Test
    func denseVisibleSelectionKeepsLastIndexAndOmitsMissingItems() {
        let a = makeItem("a.txt")
        let b = makeItem("b.txt")
        let missing = makeItem("missing.txt")
        let visibleItems = [a, b, missing, a]
        let result = FileBrowserDirectoryState.selectedVisibleItems(
            selectedItemIDs: [a.id, b.id, missing.id],
            visibleItems: visibleItems,
            allItemLookup: FileBrowserDirectoryState.itemLookup(for: [a, b]),
            visibleItemIndexLookup: FileBrowserDirectoryState.visibleItemIndexLookup(for: visibleItems)
        )

        #expect(result.map(\.name) == ["b.txt", "a.txt"])
    }

    @Test
    func previewURLsEmptyWhenParentSelected() {
        let a = makeItem("a.txt")
        let lookup = FileBrowserDirectoryState.itemLookup(for: [a])
        let result = FileBrowserDirectoryState.previewURLs(
            isParentDirectorySelected: true,
            selectedItemIDs: [a.id],
            allItemLookup: lookup
        )
        #expect(result.isEmpty)
    }

    @Test
    func previewURLsReturnSortedURLsForSelection() {
        let a = makeItem("a.txt")
        let b = makeItem("b.txt")
        let lookup = FileBrowserDirectoryState.itemLookup(for: [a, b])
        let result = FileBrowserDirectoryState.previewURLs(
            isParentDirectorySelected: false,
            selectedItemIDs: [b.id, a.id],
            allItemLookup: lookup
        )
        #expect(result.map(\.path) == [a.url.path, b.url.path])
    }

    @Test
    func previewURLsIncludeRealDirectoriesAlongsideFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-preview-folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folderURL = root.appendingPathComponent("docs.md", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
        let fileURL = root.appendingPathComponent("notes.txt")
        try Data().write(to: fileURL)
        let folder = FileItem(url: folderURL)
        let file = FileItem(url: fileURL)

        let result = FileBrowserDirectoryState.previewURLs(
            isParentDirectorySelected: false,
            selectedItemIDs: [folder.id, file.id],
            allItemLookup: FileBrowserDirectoryState.itemLookup(for: [folder, file])
        )

        #expect(result == [folder.url, file.url])
    }

    @Test
    func previewURLsExcludeArchiveDirectories() {
        let archiveURL = directory.appendingPathComponent("sample.zip")
        let folder = FileItem(
            zipEntry: ZipArchiveEntry(path: "docs/", isDirectory: true, size: 0, modified: nil),
            archiveURL: archiveURL
        )

        let result = FileBrowserDirectoryState.previewURLs(
            isParentDirectorySelected: false,
            selectedItemIDs: [folder.id],
            allItemLookup: FileBrowserDirectoryState.itemLookup(for: [folder])
        )

        #expect(result.isEmpty)
    }

    @Test
    func directoryInfoUsesItsAbsolutePath() async throws {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-preview-info-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folderURL) }

        let info = await PreviewFileInfoLoader.load(for: folderURL, isDirectory: true)

        #expect(!info.kind.isEmpty)
        #expect(info.size == String(localized: "Folder"))
        #expect(info.location == folderURL.standardizedFileURL.path(percentEncoded: false))
        #expect(info.created != "-")
        #expect(info.modified != "-")
        #expect(info.permissions != "-")
    }
}
#endif
