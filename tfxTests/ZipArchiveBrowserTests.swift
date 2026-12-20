#if os(macOS)
import Foundation
import Testing
import zlib
@testable import tfx

@Suite("ZipArchiveBrowser")
struct ZipArchiveBrowserTests {
    /// Minimal stored ZIP fixture. Header names are supplied verbatim so malformed
    /// paths and oversized declarations can be tested without external tools.
    private func makeZip(_ entries: [(name: String, body: Data, declaredSize: UInt32?)], at url: URL) throws {
        var archive = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let size = entry.declaredSize ?? UInt32(entry.body.count)
            let crc = UInt32(entry.body.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(entry.body.count)) })
            let offset = UInt32(archive.count)
            archive.le32(0x04034b50)
            archive.le16(20); archive.le16(0x0800); archive.le16(0)
            archive.le16(0); archive.le16(0)
            archive.le32(crc); archive.le32(UInt32(entry.body.count)); archive.le32(size)
            archive.le16(UInt16(name.count)); archive.le16(0)
            archive.append(name); archive.append(entry.body)
            central.le32(0x02014b50)
            central.le16(20); central.le16(20); central.le16(0x0800); central.le16(0)
            central.le16(0); central.le16(0)
            central.le32(crc); central.le32(UInt32(entry.body.count)); central.le32(size)
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0)
            central.le16(0); central.le16(0); central.le32(0); central.le32(offset)
            central.append(name)
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        archive.le32(0x06054b50)
        archive.le16(0); archive.le16(0)
        archive.le16(UInt16(entries.count)); archive.le16(UInt16(entries.count))
        archive.le32(UInt32(central.count)); archive.le32(centralOffset); archive.le16(0)
        try archive.write(to: url)
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test func preparedListingSurvivesArchiveRemovalAndRejectsCancelledPreparation() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("listing.zip")
        try makeZip([("parent/file.txt", Data([1]), nil), ("empty/", Data(), nil)], at: archive)
        let location = ZipArchiveLocation(archiveURL: archive, innerPath: "parent")
        let prepared = try ZipArchiveBrowser.prepareDirectory(location)
        #expect(prepared.entries.map(\.path) == ["parent/file.txt"])
        #expect(try ZipArchiveBrowser.prepareDirectory(
            ZipArchiveLocation(archiveURL: archive, innerPath: "empty")
        ).entries.isEmpty)
        #expect(throws: Error.self) {
            try ZipArchiveBrowser.prepareDirectory(ZipArchiveLocation(archiveURL: archive, innerPath: "missing"))
        }
        let cancelled = DirectoryLoadCancellation()
        cancelled.cancel()
        #expect(throws: Error.self) {
            try ZipArchiveBrowser.prepareDirectory(location, cancellation: cancelled)
        }
        try FileManager.default.removeItem(at: archive)
        let items: [FileItem] = try await withCheckedThrowingContinuation { continuation in
            FileBrowserDirectoryLoader.load(
                directory: archive.appendingPathComponent("parent"), chunkSize: 100,
                cancellation: DirectoryLoadCancellation(), preparedZipListing: prepared,
                publishHeader: { result in
                    if case let .failure(error) = result { continuation.resume(throwing: error) }
                },
                publishBatch: { items, isFinal in
                    if isFinal { continuation.resume(returning: items) }
                }
            )
        }
        #expect(items.map(\.url.lastPathComponent) == ["file.txt"])
    }

    @Test func cachedArchiveMetadataDistinguishesPhysicalAndVirtualFiles() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("physical.zip")
        try makeZip([], at: archive)
        let item = FileItem(url: archive)
        #expect(item.isZipArchive)
        #expect(!item.isArchiveEntry)
        let link = root.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: archive)
        #expect(FileItem(url: link).isZipArchive)
        let folder = root.appendingPathComponent("folder.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(!FileItem(url: folder).isZipArchive)
        let virtual = FileItem(zipEntry: ZipArchiveEntry(
            path: "nested.zip", isDirectory: false, size: 0, modified: nil
        ), archiveURL: archive)
        #expect(virtual.isArchiveEntry)
        #expect(!virtual.isZipArchive)
        try FileManager.default.removeItem(at: archive)
        #expect(item.isZipArchive)
        #expect(!FileItem(url: archive).isZipArchive)
    }

    @Test func rejectsUnsafePathsBeforeListingOrExtraction() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("bad.zip")
        let destination = root.appendingPathComponent("output")
        let sentinel = root.appendingPathComponent("sentinel")
        try Data([1]).write(to: sentinel)
        for name in ["folder/../sentinel", "/absolute", "folder/./file", "folder//file", "C:/file", "folder\\file", "folder/file\nother"] {
            try makeZip([(name, Data([2]), nil)], at: archive)
            #expect(throws: ZipArchiveBrowserError.self) { try ZipArchiveBrowser.entries(in: archive) }
            #expect(throws: ZipArchiveBrowserError.self) { try ZipArchiveBrowser.extractArchive(archive, to: destination) }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(try Data(contentsOf: sentinel) == Data([1]))
        }
    }

    @Test func literalNamesAndEmptyDirectoriesAndNoClobber() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive.zip")
        try makeZip([("folder/a[1].txt", Data([1]), nil), ("folder/empty/", Data(), nil),
                     ("folder/a1.txt", Data([2]), nil)], at: archive)
        let directory = archive.appendingPathComponent("folder")
        #expect(try ZipArchiveBrowser.entries(in: directory).count == 3)
        let destination = root.appendingPathComponent("output")
        try ZipArchiveBrowser.extractArchive(archive, to: destination)
        let literal = destination.appendingPathComponent("folder/a[1].txt")
        #expect(try Data(contentsOf: literal) == Data([1]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("folder/empty").path).isEmpty)
        try Data([3]).write(to: literal)
        #expect(throws: Error.self) { try ZipArchiveBrowser.extractArchive(archive, to: destination) }
        #expect(try Data(contentsOf: literal) == Data([3]))
        let preview = try ZipArchiveBrowser.materializedURL(for: directory.appendingPathComponent("a[1].txt"))
        defer { try? FileManager.default.removeItem(at: preview.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: preview) == Data([1]))
        let cacheRoot = preview.deletingLastPathComponent().deletingLastPathComponent()
        #expect(cacheRoot.deletingLastPathComponent() == PortablePaths.directory())
        #expect(cacheRoot.lastPathComponent.hasPrefix(".tfx-preview-cache-"))
        let rootPermissions = try FileManager.default.attributesOfItem(
            atPath: cacheRoot.path
        )[.posixPermissions] as? NSNumber
        #expect(rootPermissions?.intValue == 0o700)
        let entryPermissions = try FileManager.default.attributesOfItem(
            atPath: preview.deletingLastPathComponent().path
        )[.posixPermissions] as? NSNumber
        #expect(entryPermissions?.intValue == 0o700)
        try makeZip([("folder/a[1].txt", Data([4]), nil)], at: archive)
        let fresh = try ZipArchiveBrowser.materializedURL(for: directory.appendingPathComponent("a[1].txt"))
        defer { try? FileManager.default.removeItem(at: fresh.deletingLastPathComponent()) }
        #expect(preview != fresh)
        #expect(try Data(contentsOf: fresh) == Data([4]))
    }

    @Test func oversizedAndPartiallyWrittenArchivesNeverPublish() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive.zip")
        try makeZip([("folder/good.txt", Data([1]), nil), ("folder/large.txt", Data([2]), 1_000_000_000)], at: archive)
        let destination = root.appendingPathComponent("output")
        #expect(throws: ZipArchiveBrowserError.self) { try ZipArchiveBrowser.extractArchive(archive, to: destination) }
        #expect(throws: ZipArchiveBrowserError.self) {
            try ZipArchiveBrowser.materializedURL(for: archive.appendingPathComponent("folder/large.txt"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["archive.zip"])
    }

    @Test func capsImplicitDirectoriesBeforeCreatingExtractionTree() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("many-directories.zip")
        let entries = (0..<2_000).map { index in
            (name: String(format: "p%04d", index) + "/" + String(repeating: "d/", count: 126) + "file.txt",
             body: Data(), declaredSize: nil as UInt32?)
        }
        try makeZip(entries, at: archive)
        let destination = root.appendingPathComponent("output")
        #expect(throws: ZipArchiveBrowserError.self) {
            try ZipArchiveBrowser.extractArchive(archive, to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func zipPreflightUsesTheSharedOperationDeadline() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive.zip")
        try makeZip([("folder/file.txt", Data([1]), nil)], at: archive)
        let virtualFolder = archive.appendingPathComponent("folder")
        let expiredDeadline = ContinuousClock.now.advanced(by: .seconds(-1))
        #expect(throws: ZipArchiveBrowserError.self) {
            try ZipArchiveBrowser.totalSize(of: virtualFolder, deadline: expiredDeadline)
        }
        let destination = root.appendingPathComponent("copied-folder")
        var budget = ZipArchiveReader.maxExtractedBytes
        #expect(throws: ZipArchiveBrowserError.self) {
            try ZipArchiveBrowser.copyVirtualItem(virtualFolder, to: destination, progress: nil,
                                                  remainingBudget: &budget, deadline: expiredDeadline)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func capsAggregateImplicitDirectoryPathBytes() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive.zip")
        try makeZip([("placeholder", Data(), nil)], at: archive)
        let reader = try ZipArchiveReader(url: archive)
        let longComponent = String(repeating: "b", count: 250)
        let entries = (0..<2_000).map { index in
            let firstComponent = String(repeating: "a", count: 240) + String(format: "%04d", index)
            let path = ([firstComponent] + Array(repeating: longComponent, count: 15) + ["file.txt"])
                .joined(separator: "/")
            return ZipArchiveReader.Entry(name: path, rawName: Data(path.utf8), isDirectory: false,
                                          flags: 0, method: 0, crc: 0, compressedSize: 0, size: 0, localOffset: 0)
        }
        #expect(throws: ZipArchiveBrowserError.self) {
            try ZipArchiveBrowser.validateMaterializedNodeCount(entries, reader: reader, prefix: "")
        }
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func le32(_ value: UInt32) {
        le16(UInt16(truncatingIfNeeded: value))
        le16(UInt16(truncatingIfNeeded: value >> 16))
    }
}
#endif
