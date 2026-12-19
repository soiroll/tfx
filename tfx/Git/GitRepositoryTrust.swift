#if os(macOS)
import CryptoKit
import Darwin
import Foundation

/// A work tree discovered entirely through filesystem metadata. A fingerprint
/// is available only when the Git directory and its configuration can be read
/// without running Git or following configuration includes.
nonisolated struct GitRepositoryIdentity: Equatable, Sendable {
    let root: URL
    let gitDirectory: URL?
    let commonDirectory: URL?
    let fingerprint: String?

    nonisolated static func discover(near directory: URL) -> Self? {
        var root = canonicalDirectory(directory)
        while true {
            let marker = root.appendingPathComponent(".git")
            // A malformed marker blocks discovery of an ancestor repository.
            // Git must never be asked to discover the repository itself.
            do {
                _ = try FileManager.default.attributesOfItem(atPath: marker.path)
                return identity(root: root, marker: marker)
            } catch let error as NSError {
                guard error.domain == NSCocoaErrorDomain,
                      error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
                else { return nil }
            }
            guard root.path != "/" else { return nil }
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else { return nil }
            root = parent
        }
    }

    nonisolated private static func identity(root: URL, marker: URL) -> Self {
        var resolvedGitDirectory: URL?
        var resolvedCommonDirectory: URL?
        do {
            var digest = SHA256()
            try addIdentity(root, expectedType: .typeDirectory, to: &digest)
            let resolvedMarker = marker.resolvingSymlinksInPath()
            let attributes = try FileManager.default.attributesOfItem(atPath: resolvedMarker.path)
            let gitDirectory: URL
            if attributes[.type] as? FileAttributeType == .typeDirectory {
                gitDirectory = canonicalDirectory(resolvedMarker)
            } else {
                let pointer = try readFile(marker, to: &digest)
                guard let pointer, let text = String(data: pointer, encoding: .utf8),
                      text.hasPrefix("gitdir: ") else { throw InvalidMetadata() }
                gitDirectory = try resolvePath(String(text.dropFirst(8)), relativeTo: root)
            }
            try addIdentity(gitDirectory, expectedType: .typeDirectory, to: &digest)

            let commonPointer = gitDirectory.appendingPathComponent("commondir")
            let commonDirectory: URL
            if let pointer = try readFile(commonPointer, to: &digest) {
                guard let text = String(data: pointer, encoding: .utf8) else { throw InvalidMetadata() }
                commonDirectory = try resolvePath(text, relativeTo: gitDirectory)
            } else {
                commonDirectory = gitDirectory
            }
            try addIdentity(commonDirectory, expectedType: .typeDirectory, to: &digest)
            let head = gitDirectory.appendingPathComponent("HEAD").resolvingSymlinksInPath()
            let headAttributes = try FileManager.default.attributesOfItem(atPath: head.path)
            var isDirectory: ObjCBool = false
            guard headAttributes[.type] as? FileAttributeType == .typeRegular,
                  FileManager.default.fileExists(atPath: commonDirectory.appendingPathComponent("objects").path,
                                                 isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw InvalidMetadata() }
            resolvedGitDirectory = gitDirectory
            resolvedCommonDirectory = commonDirectory
            // A linked worktree's config lives in the common directory. Its
            // optional worktree config lives in the individual Git directory.
            for config in [commonDirectory.appendingPathComponent("config"),
                           gitDirectory.appendingPathComponent("config.worktree")] {
                if let data = try readFile(config, to: &digest) {
                    guard let text = String(data: data, encoding: .utf8),
                          !text.replacingOccurrences(of: "\\\n", with: "")
                            .replacingOccurrences(of: "\\\r\n", with: "")
                            .lowercased().contains("include")
                    else { throw InvalidMetadata() }
                }
            }
            let fingerprint = digest.finalize().map { String(format: "%02x", $0) }.joined()
            return Self(root: root, gitDirectory: gitDirectory,
                        commonDirectory: commonDirectory, fingerprint: fingerprint)
        } catch {
            return Self(root: root, gitDirectory: resolvedGitDirectory,
                        commonDirectory: resolvedCommonDirectory, fingerprint: nil)
        }
    }

    nonisolated private static func resolvePath(_ text: String, relativeTo directory: URL) throws -> URL {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else {
            throw InvalidMetadata()
        }
        return canonicalDirectory(URL(fileURLWithPath: path, relativeTo: directory))
    }

    nonisolated private static func canonicalDirectory(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.resolvingSymlinksInPath().path, isDirectory: true)
    }

    nonisolated private static func addIdentity(
        _ url: URL, expectedType: FileAttributeType, to digest: inout SHA256
    ) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == expectedType,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw InvalidMetadata()
        }
        addField(Data(url.path.utf8), to: &digest)
        addField(Data("\(device):\(inode)".utf8), to: &digest)
    }

    nonisolated private static func readFile(_ url: URL, to digest: inout SHA256) throws -> Data? {
        addField(Data(url.path.utf8), to: &digest)
        let resolved = url.resolvingSymlinksInPath()
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain,
                  error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
            else { throw error }
            addField(Data("missing".utf8), to: &digest)
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= 1_048_576 else {
            throw InvalidMetadata()
        }
        try addIdentity(resolved, expectedType: .typeRegular, to: &digest)
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { throw InvalidMetadata() }
        let fd = Darwin.open(resolved.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY | O_NOFOLLOW)
        guard fd >= 0 else { throw InvalidMetadata() }
        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              UInt64(bitPattern: Int64(info.st_dev)) == device.uint64Value,
              UInt64(info.st_ino) == inode.uint64Value else {
            Darwin.close(fd)
            throw InvalidMetadata()
        }
        let data = try PreviewTextLoader.readRegularDescriptor(fd, limit: 1_048_576)
        addField(data, to: &digest)
        return data
    }

    nonisolated private static func addField(_ data: Data, to digest: inout SHA256) {
        // Length delimiters prevent distinct sequences of fields hashing as
        // the same byte string.
        var count = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &count) { digest.update(bufferPointer: $0) }
        digest.update(data: data)
    }

    private struct InvalidMetadata: Error {}
}

/// Stores approvals for each canonical work-tree root. Session approvals live
/// only in this store instance, while persistent approvals live in the user's
/// application preferences. A changed fingerprint removes either approval.
nonisolated final class GitRepositoryTrustStore: @unchecked Sendable {
    enum ApprovalDuration {
        case session
        case persistent
    }

    static let shared = GitRepositoryTrustStore()
    private let defaults: UserDefaults
    private let lock = NSLock()
    private let key = "trustedGitRepositories.v2"
    private let legacyKey = "trustedGitRepositories.v1"
    private let disabledStatusKey = "disabledGitStatusRepositories.v1"
    private var sessionApprovals: [String: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: legacyKey) != nil {
            defaults.removeObject(forKey: legacyKey)
        }
    }

    func isTrusted(_ repository: GitRepositoryIdentity) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isTrustedLocked(repository)
    }

    func isStatusEnabled(for repository: GitRepositoryIdentity) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isStatusEnabledLocked(for: repository)
    }

    private func isStatusEnabledLocked(for repository: GitRepositoryIdentity) -> Bool {
        !(defaults.stringArray(forKey: disabledStatusKey) ?? []).contains(repository.root.path)
    }

    func setStatusEnabled(_ enabled: Bool, for repository: GitRepositoryIdentity) {
        lock.lock()
        defer { lock.unlock() }
        var disabled = Set(defaults.stringArray(forKey: disabledStatusKey) ?? [])
        if enabled {
            disabled.remove(repository.root.path)
        } else {
            disabled.insert(repository.root.path)
        }
        defaults.set(disabled.sorted(), forKey: disabledStatusKey)
    }

    private func isTrustedLocked(_ repository: GitRepositoryIdentity) -> Bool {
        let root = repository.root.path
        var persistentApprovals = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let persistentFingerprint = persistentApprovals[root]
        let sessionFingerprint = sessionApprovals[root]

        guard persistentFingerprint == nil || persistentFingerprint == repository.fingerprint,
              sessionFingerprint == nil || sessionFingerprint == repository.fingerprint else {
            persistentApprovals.removeValue(forKey: root)
            sessionApprovals.removeValue(forKey: root)
            defaults.set(persistentApprovals, forKey: key)
            return false
        }
        return persistentFingerprint != nil || sessionFingerprint != nil
    }

    /// Serialize process launch with revocation. Discover again immediately
    /// before starting the process so a cached work-tree identity is never an
    /// authorization to launch Git.
    func launch(_ process: Process, for repository: GitRepositoryIdentity) throws -> Bool {
        guard let current = GitRepositoryIdentity.discover(near: repository.root) else {
            revoke(root: repository.root)
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        guard current.root.path == repository.root.path else {
            revokeLocked(root: repository.root)
            return false
        }
        guard isTrustedLocked(current), current == repository,
              isStatusEnabledLocked(for: current) else { return false }
        try process.run()
        return true
    }

    /// Revalidate the exact snapshot shown in the approval prompt.
    func approve(_ repository: GitRepositoryIdentity, duration: ApprovalDuration) -> Bool {
        guard let fingerprint = repository.fingerprint,
              GitRepositoryIdentity.discover(near: repository.root) == repository else { return false }
        lock.lock()
        defer { lock.unlock() }
        let root = repository.root.path
        var approvals = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        approvals.removeValue(forKey: root)
        sessionApprovals.removeValue(forKey: root)
        switch duration {
        case .session:
            sessionApprovals[root] = fingerprint
        case .persistent:
            approvals[root] = fingerprint
        }
        defaults.set(approvals, forKey: key)
        return true
    }

    func revoke(root: URL) {
        lock.lock()
        defer { lock.unlock() }
        revokeLocked(root: root)
    }

    private func revokeLocked(root: URL) {
        var approvals = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        approvals.removeValue(forKey: root.path)
        sessionApprovals.removeValue(forKey: root.path)
        defaults.set(approvals, forKey: key)
    }

    func revokeAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
        sessionApprovals.removeAll()
    }
}

extension Notification.Name {
    static let gitRepositoryTrustDidChange = Notification.Name("gitRepositoryTrustDidChange")
}
#endif
