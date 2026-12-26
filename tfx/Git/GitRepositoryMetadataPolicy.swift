#if os(macOS)
import CryptoKit
import Darwin
import Foundation

/// Validate the local filesystem, the complete ordinary .git directory and
/// work-tree directories before allowing an approval or process launch.
/// Mutable object, ref, index and work-tree contents are not part of the
/// approval fingerprint.
nonisolated struct GitRepositoryMetadataPolicy {
    private struct InvalidMetadata: Error {}

    private enum ScanTarget {
        case metadata
        case workTree(gitInode: ino_t)
    }

    private static let maximumEntries = 100_000
    private static let maximumDepth = 64
    private static let maximumConfigBytes = 1_048_576
    private static let maximumHEADBytes = 4_096
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private let device: dev_t
    private let mount: fsid_t
    private let owner = geteuid()
    private let deadline = DispatchTime.now() + .seconds(2)
    private var entries = 0

    static func fingerprint(root: URL, gitDirectory: URL) throws -> String {
        let rootFD = try openRoot(root)
        defer { Darwin.close(rootFD) }
        var rootInfo = stat()
        var fileSystem = statfs()
        guard fstat(rootFD, &rootInfo) == 0, fstatfs(rootFD, &fileSystem) == 0,
              fileSystem.f_flags & UInt32(MNT_LOCAL) != 0,
              fileSystem.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0 else { throw InvalidMetadata() }
        let volume = try root.resourceValues(forKeys: [
            .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey
        ])
        guard volume.volumeIsLocal == true, volume.volumeIsInternal == true,
              volume.volumeIsRemovable == false, volume.volumeIsEjectable == false else { throw InvalidMetadata() }

        var policy = Self(device: rootInfo.st_dev, mount: fileSystem.f_fsid)
        try policy.validate(rootInfo, type: S_IFDIR)
        try requireSafeACL(rootFD)
        let gitFD = openat(rootFD, ".git", directoryFlags)
        guard gitFD >= 0 else { throw InvalidMetadata() }
        defer { Darwin.close(gitFD) }
        let gitInfo = try policy.directoryInfo(gitFD)
        // Explicit lookup also detects alternate spellings of these paths
        // on filesystems that compare names case insensitively.
        for path in ["commondir", "gitdir", "config.worktree", "worktrees", "modules"] {
            try requireAbsent(at: gitFD, name: path)
        }
        let objectsFD = openat(gitFD, "objects", directoryFlags)
        guard objectsFD >= 0 else { throw InvalidMetadata() }
        defer { Darwin.close(objectsFD) }
        _ = try policy.directoryInfo(objectsFD)
        let infoFD = openat(objectsFD, "info", directoryFlags)
        if infoFD >= 0 {
            defer { Darwin.close(infoFD) }
            _ = try policy.directoryInfo(infoFD)
            try requireAbsent(at: infoFD, name: "alternates")
            try requireAbsent(at: infoFD, name: "http-alternates")
        } else if errno != ENOENT {
            throw InvalidMetadata()
        }
        let refsFD = openat(gitFD, "refs", directoryFlags)
        guard refsFD >= 0 else { throw InvalidMetadata() }
        defer { Darwin.close(refsFD) }
        _ = try policy.directoryInfo(refsFD)

        try policy.scan(gitFD, components: [], target: .metadata)
        let (head, _) = try policy.readFile(at: gitFD, name: "HEAD", limit: maximumHEADBytes)
        guard validHEAD(head) else { throw InvalidMetadata() }
        let (config, configInfo) = try policy.readFile(at: gitFD, name: "config", limit: maximumConfigBytes)
        guard GitRepositoryConfigPolicy.permits(config) else { throw InvalidMetadata() }
        // Even when submodule status is disabled, Git probes untracked
        // directories for nested repositories and can follow their gitfiles.
        try policy.scan(rootFD, components: [], target: .workTree(gitInode: gitInfo.st_ino))

        var digest = SHA256()
        addIdentity(rootInfo, path: root.path, to: &digest)
        addIdentity(gitInfo, path: gitDirectory.path, to: &digest)
        addIdentity(configInfo, path: gitDirectory.appendingPathComponent("config").path, to: &digest)
        addField(config, to: &digest)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func openRoot(_ root: URL) throws -> Int32 {
        // Follow any canonical system aliases (e.g. /var) first, and walk
        // the actual ancestors without following links. A shared writable
        // non-sticky ancestor can allow others to replace the work tree.
        guard let resolved = realpath(root.path, nil) else { throw InvalidMetadata() }
        defer { free(resolved) }
        guard let path = String(validatingCString: resolved) else { throw InvalidMetadata() }
        var directory = Darwin.open("/", directoryFlags)
        guard directory >= 0 else { throw InvalidMetadata() }
        do {
            for component in path.split(separator: "/") {
                try validateAncestor(directory)
                let next = openat(directory, String(component), directoryFlags)
                guard next >= 0 else { throw InvalidMetadata() }
                Darwin.close(directory)
                directory = next
            }
            return directory
        } catch {
            Darwin.close(directory)
            throw error
        }
    }

    private static func validateAncestor(_ descriptor: Int32) throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == 0 || info.st_uid == geteuid(),
              info.st_mode & (S_IWGRP | S_IWOTH) == 0 || info.st_mode & S_ISVTX != 0 else {
            throw InvalidMetadata()
        }
        // macOS's home and Documents directories commonly have a deny-delete
        // ACL; deny entries cannot grant privileges beyond the mode bits.
        try requireSafeACL(descriptor, allowingDenyEntries: true)
    }

    private static func requireSafeACL(_ descriptor: Int32, allowingDenyEntries: Bool = false) throws {
        errno = 0
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT else { throw InvalidMetadata() }
            return
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard allowingDenyEntries else { throw InvalidMetadata() }
        var entry: acl_entry_t?
        var entryID = ACL_FIRST_ENTRY
        while true {
            errno = 0
            guard acl_get_entry(acl, Int32(entryID.rawValue), &entry) == 0 else {
                // Darwin reports EINVAL when no further entry exists.
                guard errno == EINVAL else { throw InvalidMetadata() }
                return
            }
            var tag = acl_tag_t(rawValue: 0)
            guard let entry, acl_get_tag_type(entry, &tag) == 0,
                  tag == ACL_EXTENDED_DENY else { throw InvalidMetadata() }
            entryID = ACL_NEXT_ENTRY
        }
    }

    private func validate(_ info: stat, type: mode_t) throws {
        guard info.st_dev == device, info.st_uid == owner, info.st_mode & S_IFMT == type,
              info.st_mode & (S_IWGRP | S_IWOTH) == 0 else { throw InvalidMetadata() }
        if type == S_IFREG, info.st_nlink != 1 { throw InvalidMetadata() }
    }

    private func directoryInfo(_ fd: Int32) throws -> stat {
        var info = stat()
        var fileSystem = statfs()
        guard fstat(fd, &info) == 0, fstatfs(fd, &fileSystem) == 0,
              fileSystem.f_fsid.val.0 == mount.val.0, fileSystem.f_fsid.val.1 == mount.val.1
        else { throw InvalidMetadata() }
        try validate(info, type: S_IFDIR)
        try Self.requireSafeACL(fd)
        return info
    }

    private mutating func scan(_ fd: Int32, components: [String], target: ScanTarget) throws {
        guard components.count <= Self.maximumDepth else { throw InvalidMetadata() }
        if case .workTree = target, !components.isEmpty {
            // Lookup by name also detects filesystem-specific aliases of
            // .git. The marker is rejected regardless of its type.
            try Self.requireAbsent(at: fd, name: ".git")
        }
        let duplicated = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        guard duplicated >= 0 else { throw InvalidMetadata() }
        guard let directory = fdopendir(duplicated) else {
            Darwin.close(duplicated)
            throw InvalidMetadata()
        }
        defer { closedir(directory) }
        while true {
            guard DispatchTime.now() < deadline else { throw InvalidMetadata() }
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw InvalidMetadata() }
                return
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name else { throw InvalidMetadata() }
            if name == "." || name == ".." { continue }
            entries += 1
            guard entries <= Self.maximumEntries else { throw InvalidMetadata() }
            switch target {
            case .metadata:
                guard !Self.unsupported(name: name, in: components) else { throw InvalidMetadata() }
            case .workTree:
                // Ordinary work-tree files (including symlinks) require no
                // file-content or ownership checks. Skip known non-directory
                // entries without a stat; unknown entry types are inspected.
                guard components.isEmpty || name.lowercased() != ".git" else { throw InvalidMetadata() }
                let type = Int32(entry.pointee.d_type)
                if name.lowercased() != ".git", type != DT_DIR, type != DT_UNKNOWN { continue }
            }

            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw InvalidMetadata() }
            if case let .workTree(gitInode) = target {
                if components.isEmpty, info.st_dev == device, info.st_ino == gitInode,
                   info.st_mode & S_IFMT == S_IFDIR {
                    continue // The root Git directory was validated separately.
                }
                guard name.lowercased() != ".git" else { throw InvalidMetadata() }
                if info.st_mode & S_IFMT != S_IFDIR { continue }
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                try validate(info, type: S_IFREG)
                // O_EVTONLY permits inspecting ACLs without reading file
                // contents, including large objects and pack files.
                let child = openat(fd, name, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw InvalidMetadata() }
                defer { Darwin.close(child) }
                var opened = stat()
                guard fstat(child, &opened) == 0, opened.st_ino == info.st_ino else {
                    throw InvalidMetadata()
                }
                try validate(opened, type: S_IFREG)
                try Self.requireSafeACL(child)
            case S_IFDIR:
                try validate(info, type: S_IFDIR)
                let child = openat(fd, name, Self.directoryFlags)
                guard child >= 0 else { throw InvalidMetadata() }
                defer { Darwin.close(child) }
                let opened = try directoryInfo(child)
                guard opened.st_ino == info.st_ino else { throw InvalidMetadata() }
                try scan(child, components: components + [name.lowercased()], target: target)
            default:
                throw InvalidMetadata()
            }
        }
    }

    private static func unsupported(name: String, in components: [String]) -> Bool {
        let name = name.lowercased()
        if components.isEmpty {
            return ["commondir", "gitdir", "config.worktree", "worktrees", "modules"].contains(name)
                || name.hasPrefix("sharedindex.")
        }
        if components == ["objects", "info"] {
            return name == "alternates" || name == "http-alternates"
        }
        if components == ["objects", "pack"] {
            return name.hasSuffix(".promisor")
        }
        return false
    }

    private static func requireAbsent(at fd: Int32, name: String) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw InvalidMetadata()
        }
    }

    private func readFile(at directory: Int32, name: String, limit: Int) throws -> (Data, stat) {
        let fd = openat(directory, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY | O_NOFOLLOW)
        guard fd >= 0 else { throw InvalidMetadata() }
        defer { Darwin.close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw InvalidMetadata() }
        try validate(before, type: S_IFREG)
        try Self.requireSafeACL(fd)
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        guard copy >= 0 else { throw InvalidMetadata() }
        let data = try BoundedFileReader.readRegularDescriptor(copy, limit: limit)
        var after = stat()
        guard fstat(fd, &after) == 0 else { throw InvalidMetadata() }
        try validate(after, type: S_IFREG)
        try Self.requireSafeACL(fd)
        guard before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw InvalidMetadata() }
        var named = stat()
        guard fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_ino == after.st_ino else { throw InvalidMetadata() }
        try validate(named, type: S_IFREG)
        return (data, after)
    }

    private static func validHEAD(_ data: Data) -> Bool {
        guard var value = String(data: data, encoding: .utf8) else { return false }
        if value.hasSuffix("\n") { value.removeLast() }
        if value.hasPrefix("ref: ") {
            return GitRepositoryConfigPolicy.isBranchRef(String(value.dropFirst(5)))
        }
        return value.utf8.count == 40 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func addIdentity(_ info: stat, path: String, to digest: inout SHA256) {
        addField(Data(path.utf8), to: &digest)
        addField(Data("\(info.st_dev):\(info.st_ino)".utf8), to: &digest)
    }

    private static func addField(_ data: Data, to digest: inout SHA256) {
        var count = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &count) { digest.update(bufferPointer: $0) }
        digest.update(data: data)
    }
}
#endif
