#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import tfx

/// Tests for `FileBrowserFilterSort`. Uses a temporary directory with real
/// files so `FileItem` properties (`isHidden`, `searchName`, `isDirectory`)
/// reflect the values the production code reads from disk.
@Suite("FileBrowserFilterSort")
struct FileBrowserFilterSortTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-filtersort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeFile(_ name: String, in dir: URL) throws -> FileItem {
        let url = dir.appendingPathComponent(name)
        try Data().write(to: url)
        return FileItem(url: url)
    }

    private static func writeFolder(_ name: String, in dir: URL) throws -> FileItem {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return FileItem(url: url)
    }

    private static func writeImage(_ name: String, width: Int, height: Int, in dir: URL) throws -> FileItem {
        let url = dir.appendingPathComponent(name)
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return FileItem(url: url)
    }

    @Test
    func filteringSortedSnapshotPreservesAllSortOrders() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let items = try [
            Self.writeFile("alpha 10.txt", in: dir),
            Self.writeFile("alpha 2.txt", in: dir),
            Self.writeFile(".alpha", in: dir),
            Self.writeFolder("alpha folder", in: dir),
            Self.writeFile("beta.txt", in: dir)
        ]
        for key in [FileSortKey.fastName, .name, .size, .dimensions, .kind, .modified, .created] {
            for ascending in [true, false] {
                for hidden in [true, false] {
                    let sorted = try #require(FileBrowserFilterSort.filteredAndSortedItems(
                        items, query: "", showsHiddenFiles: hidden, sortKey: key,
                        sortAscending: ascending, cancellation: FilterSortCancellation()
                    ))
                    let cached = FileBrowserFilterSort.filteredItems(
                        sorted, query: "alpha", showsHiddenFiles: true,
                        cancellation: FilterSortCancellation()
                    )
                    let fresh = FileBrowserFilterSort.filteredAndSortedItems(
                        items, query: "alpha", showsHiddenFiles: hidden, sortKey: key,
                        sortAscending: ascending, cancellation: FilterSortCancellation()
                    )
                    #expect(cached?.map(\.id) == fresh?.map(\.id))
                    #expect(FileBrowserFilterSort.filteredItems(
                        sorted, query: "", showsHiddenFiles: true,
                        cancellation: FilterSortCancellation()
                    )?.map(\.id) == sorted.map(\.id))
                }
            }
        }
    }

    @Test
    func emptyInputReturnsEmpty() {
        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [],
            query: "",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )
        #expect(result == [])
    }

    @Test
    func cancellationReturnsNil() {
        let cancellation = FilterSortCancellation()
        cancellation.cancel()
        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [],
            query: "",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: cancellation
        )
        #expect(result == nil)
    }

    @Test
    func directoriesSortBeforeFiles() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try Self.writeFile("alpha.txt", in: dir)
        let folder = try Self.writeFolder("beta", in: dir)

        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [file, folder],
            query: "",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )

        let names = result?.map(\.name)
        #expect(names == ["beta", "alpha.txt"])
    }

    @Test
    func hiddenFilesAreFilteredWhenDisabled() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let visible = try Self.writeFile("visible.txt", in: dir)
        let hidden = try Self.writeFile(".hidden", in: dir)

        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [visible, hidden],
            query: "",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )

        let names = result?.map(\.name)
        #expect(names == ["visible.txt"])
    }

    @Test
    func hiddenFilesAreShownWhenEnabled() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let visible = try Self.writeFile("visible.txt", in: dir)
        let hidden = try Self.writeFile(".hidden", in: dir)

        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [visible, hidden],
            query: "",
            showsHiddenFiles: true,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )

        #expect(result?.count == 2)
    }

    @Test
    func searchQueryNarrowsResults() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let alpha = try Self.writeFile("alpha.txt", in: dir)
        let beta = try Self.writeFile("beta.txt", in: dir)

        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [alpha, beta],
            query: "alp",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )

        #expect(result?.count == 1)
        #expect(result?.first?.name == "alpha.txt")
    }

    @Test
    func descendingSortReversesOrder() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let alpha = try Self.writeFile("alpha.txt", in: dir)
        let beta = try Self.writeFile("beta.txt", in: dir)

        let result = FileBrowserFilterSort.filteredAndSortedItems(
            [alpha, beta],
            query: "",
            showsHiddenFiles: false,
            sortKey: .fastName,
            sortAscending: false,
            cancellation: FilterSortCancellation()
        )

        let names = result?.map(\.name)
        #expect(names == ["beta.txt", "alpha.txt"])
    }

    @Test
    func dimensionsSortUsesTotalPixelCountAndKeepsUnknownsLast() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let largerAreaButNarrow = try Self.writeImage("large-area.png", width: 2, height: 100, in: dir)
        let equalAreaButWide = try Self.writeImage("wide-tie.png", width: 10, height: 20, in: dir)
        let smallerArea = try Self.writeImage("small-area.png", width: 10, height: 10, in: dir)
        let nonImage = try Self.writeFile("notes.txt", in: dir)
        let folder = try Self.writeFolder("folder", in: dir)

        let ascending = FileBrowserFilterSort.filteredAndSortedItems(
            [largerAreaButNarrow, nonImage, smallerArea, equalAreaButWide, folder],
            query: "",
            showsHiddenFiles: false,
            sortKey: .dimensions,
            sortAscending: true,
            cancellation: FilterSortCancellation()
        )
        let descending = FileBrowserFilterSort.filteredAndSortedItems(
            [largerAreaButNarrow, nonImage, smallerArea, equalAreaButWide, folder],
            query: "",
            showsHiddenFiles: false,
            sortKey: .dimensions,
            sortAscending: false,
            cancellation: FilterSortCancellation()
        )

        #expect(ascending?.map(\.name) == ["folder", "small-area.png", "large-area.png", "wide-tie.png", "notes.txt"])
        #expect(descending?.map(\.name) == ["folder", "wide-tie.png", "large-area.png", "small-area.png", "notes.txt"])
    }
}
#endif
