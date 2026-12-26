#if os(macOS)
import CryptoKit
import Darwin
import Foundation
import Security

/// Select Git by an absolute installation path, independently of xcode-select,
/// PATH, the repository and the user's shell environment.
nonisolated struct VerifiedGitExecutable {
    let url: URL
    private let snapshot: FileSnapshot

    private static let candidates = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git"
    ]

    static func locate() -> Self? {
        for path in candidates {
            let url = URL(fileURLWithPath: path)
            guard let before = secureSnapshot(at: url),
                  hasAppleGitSignature(at: url),
                  secureSnapshot(at: url) == before else { continue }
            return Self(url: url, snapshot: before)
        }
        return nil
    }

    /// Recheck inside the trust store's launch authorization. A replaced or
    /// modified executable must go through signature verification again.
    func isUnchanged() -> Bool {
        Self.secureSnapshot(at: url) == snapshot
    }

    private static func hasAppleGitSignature(at url: URL) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(
            "anchor apple and identifier \"com.apple.git\"" as CFString,
            SecCSFlags(), &requirement
        ) == errSecSuccess, let requirement else { return false }

        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess,
              let code else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
        let mode: mode_t
        let owner: uid_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
            mode = info.st_mode
            owner = info.st_uid
        }
    }

    private struct FileSnapshot: Equatable {
        let identity: FileIdentity
        let digest: SHA256.Digest
    }

    /// Every component is checked on an opened descriptor. Symlinks, writable
    /// ancestors and extended ACLs are rejected. Consequently a non-root user
    /// cannot replace the executable between verification and posix_spawn.
    private static func secureSnapshot(at url: URL) -> FileSnapshot? {
        let components = url.pathComponents.dropFirst()
        guard let filename = components.last else { return nil }

        var directory = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        guard secureMetadata(directory, type: S_IFDIR) != nil else { return nil }

        for component in components.dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            Darwin.close(directory)
            directory = next
            guard secureMetadata(directory, type: S_IFDIR) != nil else { return nil }
        }

        let executable = openat(directory, filename, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard executable >= 0 else { return nil }
        defer { Darwin.close(executable) }
        guard let info = secureMetadata(executable, type: S_IFREG),
              info.st_mode & 0o111 != 0, info.st_mode & 0o6000 == 0 else { return nil }

        let identity = FileIdentity(info)
        let reading = fcntl(executable, F_DUPFD_CLOEXEC, 3)
        guard reading >= 0,
              let data = try? BoundedFileReader.readRegularDescriptor(reading, limit: 32 * 1024 * 1024),
              let after = secureMetadata(executable, type: S_IFREG),
              FileIdentity(after) == identity else { return nil }

        // Confirm that the descriptor still names the executable at its path.
        var named = stat()
        guard lstat(url.path, &named) == 0, FileIdentity(named) == identity else { return nil }
        return FileSnapshot(identity: identity, digest: SHA256.hash(data: data))
    }

    private static func secureMetadata(_ descriptor: Int32, type: mode_t) -> stat? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == type,
              info.st_uid == 0, info.st_mode & 0o022 == 0 else { return nil }

        // Darwin reports ENOENT when no extended ACL is present. Any other
        // error, and any ACL entry, prevents establishing root-only writes.
        errno = 0
        if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return nil
        } else if errno != ENOENT {
            return nil
        }
        return info
    }
}
#endif
