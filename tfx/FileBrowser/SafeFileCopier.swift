#if os(macOS)
import Darwin
import Foundation

nonisolated enum SafeFileCopierError: LocalizedError {
    case cancelled
    case sourceChanged(URL)
    case metadataNotPreserved(URL)
    case recoveryRequired(URL)
    case destinationChanged(URL)
    case operationBusy
    case treeLimitExceeded

    var errorDescription: String? {
        switch self {
        case .cancelled: return String(localized: "File copy cancelled.")
        case let .sourceChanged(url): return String(localized: "Source changed during copy: \(url.path)")
        case let .metadataNotPreserved(url): return String(localized: "Cannot preserve file metadata: \(url.path)")
        case let .recoveryRequired(url): return String(localized: "Original file remains at: \(url.path)")
        case let .destinationChanged(url): return String(localized: "Destination changed during operation: \(url.path)")
        case .operationBusy: return String(localized: "Another file operation is finishing. Try again.")
        case .treeLimitExceeded: return String(localized: "File operation exceeds the safe tree size limit.")
        }
    }
}

nonisolated enum SafeFileCopier {
    private static let chunkSize = 1 << 20
    private static let mutationLock = NSRecursiveLock()

    struct FileStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let uid: uid_t
        let gid: gid_t
        let size: off_t
        let links: nlink_t
        let flags: UInt32
        let modified: Int64
        let modifiedNanoseconds: Int
        let changed: Int64
        let changedNanoseconds: Int
        let created: Int64
        let createdNanoseconds: Int

        init(_ value: stat) {
            device = value.st_dev
            inode = value.st_ino
            mode = value.st_mode
            uid = value.st_uid
            gid = value.st_gid
            size = value.st_size
            links = value.st_nlink
            flags = value.st_flags
            modified = Int64(value.st_mtimespec.tv_sec)
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changed = Int64(value.st_ctimespec.tv_sec)
            changedNanoseconds = value.st_ctimespec.tv_nsec
            created = Int64(value.st_birthtimespec.tv_sec)
            createdNanoseconds = value.st_birthtimespec.tv_nsec
        }

        var type: mode_t { mode & S_IFMT }

        func sameAfterRename(as other: FileStamp) -> Bool {
            device == other.device && inode == other.inode && links == other.links && size == other.size
                && sameMetadata(as: other)
        }

        func sameMetadata(as other: FileStamp) -> Bool {
            mode == other.mode && uid == other.uid && gid == other.gid && flags == other.flags
                && modified == other.modified && modifiedNanoseconds == other.modifiedNanoseconds
                && created == other.created && createdNanoseconds == other.createdNanoseconds
        }
    }

    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ stamp: FileStamp) { device = stamp.device; inode = stamp.inode }
    }

    struct SourceSnapshot {
        fileprivate let entries: [String: FileStamp]
    }

    struct CopyReceipt {
        fileprivate let source: SourceSnapshot
        fileprivate let destination: SourceSnapshot
        fileprivate let destinationURL: URL
    }

    static func withMutationLock<T>(_ action: () throws -> T) throws -> T {
        // Synchronous UI operations must remain responsive while a background move commits.
        if Thread.isMainThread {
            guard mutationLock.try() else { throw SafeFileCopierError.operationBusy }
        } else { mutationLock.lock() }
        defer { mutationLock.unlock() }
        return try action()
    }

    static func currentStamp(_ url: URL) -> FileStamp? { try? stamp(url) }

    static func validateSource(_ source: URL, expected: FileStamp?) throws {
        guard let expected, try stamp(source) == expected else {
            throw SafeFileCopierError.sourceChanged(source)
        }
    }

    static let maxTreeEntries = 250_000

    static func validateTransfer(from source: URL, to destination: URL, moving: Bool) throws {
        let sourceStamp = try stamp(source)
        if let target = currentStamp(destination), sourceStamp.device == target.device, sourceStamp.inode == target.inode {
            throw SafeFileCopierError.destinationChanged(destination)
        }
        if moving && sourceStamp.type == S_IFDIR {
            let sourcePath = source.resolvingSymlinksInPath().path
            let targetParent = destination.deletingLastPathComponent().resolvingSymlinksInPath().path
            let prefix = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
            guard targetParent != sourcePath && !targetParent.hasPrefix(prefix) else {
                throw SafeFileCopierError.destinationChanged(destination)
            }
        }
    }

    static func totalSize(of url: URL, progress: Progress? = nil) -> Int64 {
        guard progress?.isCancelled != true, let root = try? stamp(url) else { return 0 }
        if root.type == S_IFREG { return root.size }
        guard root.type == S_IFDIR, let enumerator = FileManager.default.enumerator(at: url,
            includingPropertiesForKeys: nil) else { return 0 }
        var size: Int64 = 0
        // The root itself counts toward the same tree limit enforced by the
        // copy snapshot. This walk is only a progress estimate, so stop at
        // the limit and let the snapshot report an oversized tree. Same-volume
        // moves can still use their atomic rename fast path.
        var visitedEntries = 1
        for case let item as URL in enumerator {
            if progress?.isCancelled == true { break }
            guard visitedEntries < maxTreeEntries else { break }
            visitedEntries += 1
            guard let value = try? stamp(item), value.type == S_IFREG else { continue }
            let (sum, overflow) = size.addingReportingOverflow(value.size)
            size = overflow ? .max : sum
        }
        return size
    }

    /// Publish only a complete copy, using an exclusive atomic rename for a new destination.
    @discardableResult
    static func publishCopy(from source: URL, to destination: URL, replacing: Bool,
                            progress: Progress, requireMoveSafe: Bool = false,
                            expectedReplacement: FileStamp? = nil,
                            expectedSource: FileStamp? = nil) throws -> CopyReceipt {
        try validateTransfer(from: source, to: destination, moving: requireMoveSafe)
        let replacement = replacing ? (expectedReplacement ?? currentStamp(destination)) : nil
        let staging = try makePrivateDirectory(in: destination.deletingLastPathComponent())
        var preserveStaging = false
        defer { if !preserveStaging { try? FileManager.default.removeItem(at: staging) } }
        let payload = staging.appendingPathComponent("payload")
        let snapshot = try snapshot(of: source, excluding: staging, progress: progress)
        if let expectedSource {
            guard snapshot.entries[""] == expectedSource else { throw SafeFileCopierError.sourceChanged(source) }
        }
        if requireMoveSafe {
            // Moving a subset of a hard-linked group to another volume would destroy a link relationship.
            let linked = Dictionary(grouping: snapshot.entries.values.filter { $0.type == S_IFREG && $0.links > 1 }, by: FileIdentity.init)
            guard linked.values.allSatisfy({ $0.count == Int($0[0].links) }) else {
                throw SafeFileCopierError.metadataNotPreserved(source)
            }
        }
        try copyTree(from: source, to: payload, snapshot: snapshot, progress: progress)
        try verify(snapshot, at: source, excluding: staging, progress: progress)
        try checkCancellation(progress)
        let staged = try self.snapshot(of: payload, progress: progress)
        return try withMutationLock {
            try checkCancellation(progress)
            do {
                try publish(payload, to: destination, replacing: replacing, expectedReplacement: replacement)
            } catch let error as SafeFileCopierError {
                if case .recoveryRequired = error { preserveStaging = true }
                throw error
            }
            let destinationRoot = try stamp(destination)
            guard let stagedRoot = staged.entries[""], stagedRoot.sameAfterRename(as: destinationRoot) else {
                throw SafeFileCopierError.destinationChanged(destination)
            }
            var published = staged.entries
            published[""] = destinationRoot
            return CopyReceipt(source: snapshot, destination: SourceSnapshot(entries: published), destinationURL: destination)
        }
    }

    static func copy(from source: URL, to destination: URL, progress: Progress) throws {
        try publishCopy(from: source, to: destination, replacing: false, progress: progress)
    }

    /// Move the verified original into a private sibling directory before removal.
    /// If its identity or tree changed, recover the original using an exclusive rename.
    static func removeVerifiedSource(_ source: URL, snapshot: CopyReceipt, progress: Progress) throws {
        var coordinationError: NSError?
        var inner: Error?
        NSFileCoordinator().coordinate(readingItemAt: snapshot.destinationURL, options: .withoutChanges,
                                       writingItemAt: source, options: .forMoving, error: &coordinationError) { destination, url in
            do {
                try withMutationLock {
                    try verify(snapshot.destination, at: destination, progress: progress)
                    try removeCoordinatedSource(url, snapshot: snapshot.source, destination: destination,
                                                destinationSnapshot: snapshot.destination, progress: progress)
                }
            }
            catch { inner = error }
        }
        if let coordinationError { throw coordinationError }
        if let inner { throw inner }
    }

    private static func removeCoordinatedSource(_ source: URL, snapshot: SourceSnapshot, destination: URL,
                                                destinationSnapshot: SourceSnapshot, progress: Progress) throws {
        try verify(snapshot, at: source, progress: progress)
        let staging = try makePrivateDirectory(in: source.deletingLastPathComponent())
        let original = staging.appendingPathComponent("original")
        do {
            try checkCancellation(progress)
            try renameExclusive(source, original)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        do {
            try verify(snapshot, at: original, allowRootRename: true, progress: progress)
            try verify(destinationSnapshot, at: destination, progress: progress)
            try checkCancellation(progress)
        } catch {
            do { try renameExclusive(original, source) }
            catch { throw SafeFileCopierError.recoveryRequired(original) }
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        // Removal is the commit point. Do not begin a partial removal on cancellation.
        do {
            try FileManager.default.removeItem(at: original)
            try? FileManager.default.removeItem(at: staging)
        } catch {
            // The destination already holds a complete, verified copy. Preserve any remaining source.
            throw SafeFileCopierError.recoveryRequired(original)
        }
    }

    static func makePrivateDirectory(in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(".tfx-stage-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw posixError(directory) }
        return directory
    }

    static func renameExclusive(_ source: URL, _ destination: URL) throws {
        try withMutationLock {
            guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw posixError(destination)
            }
        }
    }

    static func publish(_ payload: URL, to destination: URL, replacing: Bool,
                        expectedReplacement: FileStamp? = nil) throws {
        try withMutationLock {
            guard replacing else { try renameExclusive(payload, destination); return }
            guard let expectedReplacement, expectedReplacement == currentStamp(destination) else {
                throw SafeFileCopierError.destinationChanged(destination)
            }
            let payloadStamp = try stamp(payload)
            guard renamex_np(payload.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw posixError(destination)
            }
            // Check the actual swapped occupant before it can be removed by staging cleanup.
            // If another writer won the check/rename race, swap back while the payload is intact.
            if let actual = currentStamp(payload), expectedReplacement.sameAfterRename(as: actual) { return }
            guard let current = currentStamp(destination), payloadStamp.sameAfterRename(as: current),
                  renamex_np(payload.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw SafeFileCopierError.recoveryRequired(payload)
            }
            throw SafeFileCopierError.destinationChanged(destination)
        }
    }

    private static func checkCancellation(_ progress: Progress) throws {
        if progress.isCancelled { throw SafeFileCopierError.cancelled }
    }

    private static func posixError(_ url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }

    private static func stamp(_ url: URL) throws -> FileStamp {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw posixError(url) }
        return FileStamp(value)
    }

    private static func snapshot(of root: URL, excluding: URL? = nil, progress: Progress) throws -> SourceSnapshot {
        let rootStamp = try stamp(root)
        var entries = ["": rootStamp]
        guard rootStamp.type == S_IFDIR else { return SourceSnapshot(entries: entries) }
        let rootPath = root.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let resolvedRoot = root.resolvingSymlinksInPath().path
        let resolvedPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        let excludedPath = excluding?.resolvingSymlinksInPath().path
        var failure: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        for case let item as URL in enumerator {
            try checkCancellation(progress)
            let itemPath = item.standardizedFileURL.path
            guard itemPath.hasPrefix(rootPrefix) else { throw SafeFileCopierError.sourceChanged(root) }
            let relative = String(itemPath.dropFirst(rootPrefix.count))
            if excludedPath == resolvedPrefix + relative {
                enumerator.skipDescendants()
                continue
            }
            guard entries.count < maxTreeEntries else { throw SafeFileCopierError.treeLimitExceeded }
            let value = try stamp(item)
            guard entries.updateValue(value, forKey: relative) == nil else { throw SafeFileCopierError.sourceChanged(root) }
            // Foundation does not descend into symbolic links. Calling
            // skipDescendants() on a regular file can skip sibling entries.
            // Only the explicitly excluded staging directory is skipped.
        }
        if let failure { throw failure }
        return SourceSnapshot(entries: entries)
    }

    private static func verify(_ expected: SourceSnapshot, at root: URL, excluding: URL? = nil,
                               allowRootRename: Bool = false, progress: Progress) throws {
        let actual = try snapshot(of: root, excluding: excluding, progress: progress)
        guard actual.entries.count == expected.entries.count else { throw SafeFileCopierError.sourceChanged(root) }
        for (path, value) in expected.entries {
            guard let current = actual.entries[path], (allowRootRename && path.isEmpty)
                ? value.sameAfterRename(as: current) : value == current else {
                throw SafeFileCopierError.sourceChanged(root)
            }
        }
    }

    private static func copyTree(from source: URL, to destination: URL, snapshot: SourceSnapshot,
                                 progress: Progress) throws {
        let paths = snapshot.entries.keys.sorted {
            $0.split(separator: "/").count < $1.split(separator: "/").count
        }
        var linkedOutputs: [FileIdentity: URL] = [:]
        for path in paths {
            try checkCancellation(progress)
            let input = path.isEmpty ? source : source.appendingPathComponent(path)
            let output = path.isEmpty ? destination : destination.appendingPathComponent(path)
            guard let expected = snapshot.entries[path], try stamp(input) == expected else {
                throw SafeFileCopierError.sourceChanged(input)
            }
            switch expected.type {
            case S_IFDIR:
                guard mkdir(output.path, 0o700) == 0 else { throw posixError(output) }
            case S_IFLNK:
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: input.path)
                try FileManager.default.createSymbolicLink(atPath: output.path, withDestinationPath: target)
                try copyMetadata(from: input, to: output, expected: expected, progress: progress)
            case S_IFREG:
                let identity = FileIdentity(expected)
                if let existing = linkedOutputs[identity] {
                    guard link(existing.path, output.path) == 0 else { throw posixError(output) }
                    progress.completedUnitCount += expected.size
                } else {
                    try copyFile(from: input, to: output, expected: expected, progress: progress)
                    if expected.links > 1 { linkedOutputs[identity] = output }
                }
            default:
                throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: input.path])
            }
        }
        // Apply directory permissions and dates after all children are in place.
        for path in paths.reversed() {
            guard let expected = snapshot.entries[path], expected.type == S_IFDIR else { continue }
            try checkCancellation(progress)
            let input = path.isEmpty ? source : source.appendingPathComponent(path)
            let output = path.isEmpty ? destination : destination.appendingPathComponent(path)
            try copyMetadata(from: input, to: output, expected: expected, progress: progress)
        }
    }

    private static func copyFile(from source: URL, to destination: URL, expected: FileStamp, progress: Progress) throws {
        var coordinationError: NSError?
        var inner: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges,
                               writingItemAt: destination, options: .forReplacing, error: &coordinationError) { readURL, writeURL in
            do {
                try chunkCopy(from: readURL, to: writeURL, expected: expected, progress: progress)
            } catch { inner = error }
        }
        if let coordinationError { throw coordinationError }
        if let inner { throw inner }
    }

    private static func chunkCopy(from source: URL, to destination: URL, expected: FileStamp, progress: Progress) throws {
        let descriptor = Darwin.open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError(source) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, FileStamp(metadata) == expected else {
            throw SafeFileCopierError.sourceChanged(source)
        }
        let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixError(destination) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        var remaining = expected.size
        while remaining > 0 {
            try checkCancellation(progress)
            guard let data = try input.read(upToCount: Int(min(Int64(chunkSize), remaining))), !data.isEmpty else {
                throw SafeFileCopierError.sourceChanged(source)
            }
            try output.write(contentsOf: data)
            remaining -= Int64(data.count)
            progress.completedUnitCount += Int64(data.count)
        }
        try checkCancellation(progress)
        guard fcopyfile(descriptor, fd, nil, UInt32(COPYFILE_METADATA)) == 0 else { throw posixError(destination) }
        try output.synchronize()
        try output.close()
        try restoreCreationDate(expected, at: destination)
        try verifyMetadata(from: source, to: destination, expected: expected, progress: progress)
    }

    private static func copyMetadata(from source: URL, to destination: URL, expected: FileStamp, progress: Progress) throws {
        guard try stamp(source) == expected else { throw SafeFileCopierError.sourceChanged(source) }
        guard copyfile(source.path, destination.path, nil, UInt32(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else {
            throw posixError(destination)
        }
        try restoreCreationDate(expected, at: destination)
        try verifyMetadata(from: source, to: destination, expected: expected, progress: progress)
    }

    private static func restoreCreationDate(_ expected: FileStamp, at destination: URL) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_CRTIME)
        var created = timespec(tv_sec: Int(expected.created), tv_nsec: expected.createdNanoseconds)
        guard setattrlist(destination.path, &attributes, &created, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW)) == 0 else {
            throw posixError(destination)
        }
    }

    private static func verifyMetadata(from source: URL, to destination: URL, expected: FileStamp, progress: Progress) throws {
        guard expected.sameMetadata(as: try stamp(destination)),
              try aclText(source) == aclText(destination),
              try xattrNames(source) == xattrNames(destination) else {
            throw SafeFileCopierError.metadataNotPreserved(source)
        }
        for name in try xattrNames(source) {
            try checkCancellation(progress)
            let size = getxattr(source.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0, size == getxattr(destination.path, name, nil, 0, 0, XATTR_NOFOLLOW) else {
                throw SafeFileCopierError.metadataNotPreserved(source)
            }
            // Resource forks support position-based reads; ordinary xattrs must be read whole.
            let readSize = name == "com.apple.ResourceFork" ? chunkSize : max(size, 1)
            var left = Data(count: min(readSize, size))
            var right = Data(count: min(readSize, size))
            var offset = 0
            while offset < size {
                try checkCancellation(progress)
                let count = min(readSize, size - offset)
                guard let position = UInt32(exactly: offset) else { throw SafeFileCopierError.metadataNotPreserved(source) }
                let leftCount = left.withUnsafeMutableBytes { getxattr(source.path, name, $0.baseAddress, count, position, XATTR_NOFOLLOW) }
                let rightCount = right.withUnsafeMutableBytes { getxattr(destination.path, name, $0.baseAddress, count, position, XATTR_NOFOLLOW) }
                guard leftCount == count, rightCount == count, left.prefix(count) == right.prefix(count) else {
                    throw SafeFileCopierError.metadataNotPreserved(source)
                }
                offset += count
            }
        }
        guard try stamp(source) == expected else { throw SafeFileCopierError.sourceChanged(source) }
    }

    private static func xattrNames(_ url: URL) throws -> Set<String> {
        let count = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard count >= 0 else { throw posixError(url) }
        if count == 0 { return [] }
        var names = [CChar](repeating: 0, count: count)
        guard listxattr(url.path, &names, count, XATTR_NOFOLLOW) == count else { throw posixError(url) }
        return Set(names.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
    }

    private static func aclText(_ url: URL) throws -> String? {
        guard let acl = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return nil }
            throw posixError(url)
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var length = 0
        guard let text = acl_to_text(acl, &length) else { throw posixError(url) }
        defer { acl_free(text) }
        return String(cString: text)
    }
}
#endif
