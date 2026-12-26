#if os(macOS)
import Darwin
import Foundation

/// A work tree discovered entirely through filesystem metadata. Only an
/// ordinary local repository with supported metadata has a fingerprint.
nonisolated struct GitRepositoryIdentity: Equatable, Sendable {
    let root: URL
    let gitDirectory: URL?
    let commonDirectory: URL?
    let fingerprint: String?

    nonisolated static func discover(near directory: URL) -> Self? {
        var root = canonicalDirectory(directory)
        while true {
            let marker = root.appendingPathComponent(".git", isDirectory: true)
            // Recognize malformed markers and dangling symlinks without
            // following them. They also block discovery of ancestor repos.
            var info = stat()
            if lstat(marker.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    return Self(root: root, gitDirectory: nil, commonDirectory: nil, fingerprint: nil)
                }
                let fingerprint = try? GitRepositoryMetadataPolicy.fingerprint(root: root, gitDirectory: marker)
                return Self(root: root, gitDirectory: marker, commonDirectory: marker, fingerprint: fingerprint)
            }
            guard errno == ENOENT else { return nil }
            guard root.path != "/" else { return nil }
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else { return nil }
            root = parent
        }
    }

    nonisolated private static func canonicalDirectory(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.resolvingSymlinksInPath().path, isDirectory: true)
    }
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
    private let key = "trustedGitRepositories.v3"
    private let legacyKeys = ["trustedGitRepositories.v1", "trustedGitRepositories.v2"]
    private var sessionApprovals: [String: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for legacyKey in legacyKeys {
            defaults.removeObject(forKey: legacyKey)
        }
    }

    func isTrusted(_ repository: GitRepositoryIdentity) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isTrustedLocked(repository)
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
    func launch<T>(for repository: GitRepositoryIdentity, _ start: () throws -> T) throws -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = GitRepositoryIdentity.discover(near: repository.root),
              current.root.path == repository.root.path else {
            revokeLocked(root: repository.root)
            return nil
        }
        guard isTrustedLocked(current), current == repository else { return nil }
        return try start()
    }

    /// Revalidate the exact snapshot shown in the approval prompt.
    func approve(_ repository: GitRepositoryIdentity, duration: ApprovalDuration) -> Bool {
        guard let fingerprint = repository.fingerprint else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard GitRepositoryIdentity.discover(near: repository.root) == repository else { return false }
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
