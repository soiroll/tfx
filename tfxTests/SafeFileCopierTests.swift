#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import tfx

@Suite("SafeFileCopier")
struct SafeFileCopierTests {
    private func makeFixtureDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-copier-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func queuedRequestRejectsReplacementSource() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try Data([1]).write(to: source)
        let request = FileOperationRequest(sourceURL: source, destinationURL: destination,
                                           shouldReplaceDestination: false)
        // Retain the old inode so the replacement cannot reuse it.
        try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("original"))
        try Data([2]).write(to: source)
        #expect(throws: SafeFileCopierError.self) {
            try SafeFileCopier.validateSource(source, expected: request.expectedSource)
        }
        #expect(throws: SafeFileCopierError.self) {
            try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false,
                progress: Progress(), requireMoveSafe: true, expectedSource: request.expectedSource)
        }
        #expect(try Data(contentsOf: source) == Data([2]))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func boundedSizeEstimateCountsFilesAndHonorsCancellation() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: source.appendingPathComponent("first"))
        try Data([4, 5]).write(to: source.appendingPathComponent("nested/second"))

        #expect(SafeFileCopier.totalSize(of: source) == 5)
        let cancelled = Progress(totalUnitCount: 1)
        cancelled.cancel()
        #expect(SafeFileCopier.totalSize(of: source, progress: cancelled) == 0)
    }

    @Test func verifiedMovePreservesEveryNestedSibling() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let files = ["first": Data([1]), "second": Data([2]), "nested/first": Data([3]), "nested/second": Data([4])]
        for (path, bytes) in files { try bytes.write(to: source.appendingPathComponent(path)) }
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "nested")

        let receipt = try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false,
                                                     progress: Progress(), requireMoveSafe: true)
        for (path, bytes) in files {
            try #require(Data(contentsOf: destination.appendingPathComponent(path)) == bytes)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("link").path) == "nested")
        try SafeFileCopier.removeVerifiedSource(source, snapshot: receipt, progress: Progress())
        #expect(!FileManager.default.fileExists(atPath: source.path))
        for (path, bytes) in files {
            #expect(try Data(contentsOf: destination.appendingPathComponent(path)) == bytes)
        }
    }

    @Test func publicationPreservesContestedDestinationAndRejectsIncompleteTrees() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try Data([1]).write(to: destination)
        #expect(throws: Error.self) {
            try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false, progress: Progress())
        }
        #expect(try Data(contentsOf: destination) == Data([1]))
        let pipe = source.appendingPathComponent("pipe")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        #expect(throws: Error.self) {
            try SafeFileCopier.publishCopy(from: source, to: destination, replacing: true, progress: Progress())
        }
        #expect(try Data(contentsOf: destination) == Data([1]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["destination", "source"])
        try FileManager.default.removeItem(at: pipe)
        let nested = source.appendingPathComponent("nested")
        try SafeFileCopier.publishCopy(from: source, to: nested, replacing: false, progress: Progress())
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path).isEmpty)
    }

    @Test
    func copiesDirectoryIntoItselfWithoutRecursing() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        // headline/
        //   a.txt
        //   sub/b.txt
        let source = root.appendingPathComponent("headline", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("a".utf8).write(to: source.appendingPathComponent("a.txt"))
        try Data("b".utf8).write(to: source.appendingPathComponent("sub/b.txt"))

        // Finder-style paste of the folder into itself: destination
        // lives inside the source. Must produce exactly ONE nested
        // level, not recurse until PATH_MAX.
        let destination = source.appendingPathComponent("headline", isDirectory: true)
        try SafeFileCopier.copy(from: source, to: destination, progress: Progress())

        let copiedA = destination.appendingPathComponent("a.txt")
        let copiedB = destination.appendingPathComponent("sub/b.txt")
        #expect(FileManager.default.fileExists(atPath: copiedA.path))
        #expect(FileManager.default.fileExists(atPath: copiedB.path))
        #expect(try String(contentsOf: copiedA, encoding: .utf8) == "a")
        // No second nesting level: the snapshot must not have
        // picked up the half-written destination.
        let doubleNested = destination.appendingPathComponent("headline", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: doubleNested.path))
    }

    @Test
    func preservesSymbolicLinksAsLinks() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("payload".utf8).write(to: source.appendingPathComponent("real.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("link.txt").path,
            withDestinationPath: "real.txt"
        )

        let destination = root.appendingPathComponent("bundle-copy", isDirectory: true)
        try SafeFileCopier.copy(from: source, to: destination, progress: Progress())

        let copiedLinkPath = destination.appendingPathComponent("link.txt").path
        let linkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: copiedLinkPath)
        #expect(linkTarget == "real.txt")
    }

    @Test func changedSourceIsNeverRemovedAfterPublication() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try Data([1]).write(to: source)
        let snapshot = try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false,
                                                     progress: Progress(), requireMoveSafe: true)
        try Data([2, 3]).write(to: source)
        #expect(throws: Error.self) {
            try SafeFileCopier.removeVerifiedSource(source, snapshot: snapshot, progress: Progress())
        }
        #expect(try Data(contentsOf: source) == Data([2, 3]))
        #expect(try Data(contentsOf: destination) == Data([1]))
    }

    @Test func changedDestinationNeverAuthorizesSourceRemoval() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try Data([1]).write(to: source)
        let receipt = try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false,
                                                    progress: Progress(), requireMoveSafe: true)
        try Data([8, 9]).write(to: destination, options: .atomic)
        #expect(throws: Error.self) {
            try SafeFileCopier.removeVerifiedSource(source, snapshot: receipt, progress: Progress())
        }
        #expect(try Data(contentsOf: source) == Data([1]))
        #expect(try Data(contentsOf: destination) == Data([8, 9]))
    }

    @Test func metadataAndInternalHardLinksArePreserved() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let original = source.appendingPathComponent("original")
        try Data([1, 2, 3]).write(to: original)
        try #require(link(original.path, source.appendingPathComponent("alias").path) == 0)
        let metadata = Data([4, 5, 6])
        try #require(metadata.withUnsafeBytes {
            setxattr(original.path, "com.tfx.fixture", $0.baseAddress, metadata.count, 0, 0)
        } == 0)
        let destination = root.appendingPathComponent("destination")
        try SafeFileCopier.publishCopy(from: source, to: destination, replacing: false,
                                       progress: Progress(), requireMoveSafe: true)
        let copied = destination.appendingPathComponent("original")
        let alias = destination.appendingPathComponent("alias")
        var copiedInfo = stat()
        var aliasInfo = stat()
        try #require(lstat(copied.path, &copiedInfo) == 0)
        try #require(lstat(alias.path, &aliasInfo) == 0)
        #expect(copiedInfo.st_ino == aliasInfo.st_ino)
        var actual = Data(count: metadata.count)
        #expect(actual.withUnsafeMutableBytes {
            getxattr(copied.path, "com.tfx.fixture", $0.baseAddress, metadata.count, 0, 0)
        } == metadata.count)
        #expect(actual == metadata)
        #expect(throws: SafeFileCopierError.self) {
            try SafeFileCopier.publishCopy(from: original, to: root.appendingPathComponent("single"), replacing: false,
                                           progress: Progress(), requireMoveSafe: true)
        }
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test
    func preservesPermissionsAndDates() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("script.sh")
        try Data("#!/bin/sh\n".utf8).write(to: source)
        let modified = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755, .modificationDate: modified],
            ofItemAtPath: source.path
        )

        let destination = root.appendingPathComponent("script-copy.sh")
        try SafeFileCopier.copy(from: source, to: destination, progress: Progress())

        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o755)
        let copiedModified = attributes[.modificationDate] as? Date
        #expect(copiedModified.map { abs($0.timeIntervalSince(modified)) < 1 } == true)
    }

    @Test
    func refusesToOverwriteExistingDestinationFile() throws {
        let root = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source.txt")
        let destination = root.appendingPathComponent("destination.txt")
        try Data("new".utf8).write(to: source)
        try Data("precious".utf8).write(to: destination)

        // O_EXCL: a destination that appeared after planning must
        // surface an error, not silently truncate the existing file.
        #expect(throws: (any Error).self) {
            try SafeFileCopier.copy(from: source, to: destination, progress: Progress())
        }
        #expect(try String(contentsOf: destination, encoding: .utf8) == "precious")
    }
}
#endif
