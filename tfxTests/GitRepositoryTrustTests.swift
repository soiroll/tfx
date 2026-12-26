#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import tfx

@Suite("Git repository trust", .serialized)
nonisolated struct GitRepositoryTrustTests {
    @Test
    func trustIsCanonicalPersistentAndConfigurationSpecific() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("repo", isDirectory: true)
        let git = try createMetadata(in: root)
        let child = root.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let repository = try #require(GitRepositoryIdentity.discover(near: child))
        #expect(repository.fingerprint != nil)
        #expect(GitRepositoryIdentity.discover(near: alias) == repository)

        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(!trust.isTrusted(repository))
        #expect(GitStatusReader.readStatus(root: root, trustStore: trust) == nil)
        #expect(trust.approve(repository, duration: .persistent))
        #expect(GitRepositoryTrustStore(defaults: defaults).isTrusted(repository))

        try Data("[core]\n\tfilemode = true\n".utf8).write(to: git.appendingPathComponent("config"))
        let changed = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(changed.fingerprint != repository.fingerprint)
        #expect(!trust.isTrusted(changed))
        #expect(!trust.isTrusted(repository))
        #expect(!trust.approve(repository, duration: .persistent))
        #expect(trust.approve(changed, duration: .persistent))
        trust.revoke(root: changed.root)
        #expect(!trust.isTrusted(changed))
    }

    @Test
    func linkedAndMalformedMarkersBlockAncestorDiscovery() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let common = try createMetadata(in: directory)
        let worktree = directory.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let git = common.appendingPathComponent("worktrees/linked", isDirectory: true)
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        let marker = worktree.appendingPathComponent(".git")
        try Data("gitdir: \(git.path)\n".utf8).write(to: marker)
        try Data("../..\n".utf8).write(to: git.appendingPathComponent("commondir"))
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        let repository = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(repository.root.path == worktree.resolvingSymlinksInPath().path)
        #expect(repository.fingerprint == nil)

        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: common)
        let linked = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(linked.root == repository.root)
        #expect(linked.fingerprint == nil)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createSymbolicLink(
            at: marker, withDestinationURL: directory.appendingPathComponent("missing")
        )
        let dangling = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(dangling.root == repository.root)
        #expect(dangling.fingerprint == nil)
    }

    @Test
    func ordinaryCloneConfigIsAccepted() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let config = """
        [core]
            repositoryformatversion = 0
            filemode = true
            bare = false
            logallrefupdates = true
            ignorecase = true
            precomposeunicode = true
        [remote "origin"]
            url = https://example.com/project.git
            fetch = +refs/heads/*:refs/remotes/origin/*
        [branch "main"]
            remote = origin
            merge = refs/heads/main
        """
        try Data(config.utf8).write(to: git.appendingPathComponent("config"))
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(repository.fingerprint != nil)
    }

    @Test(arguments: [
        "[include]\npath = external.config\n",
        "[includeIf \"gitdir:~/foo/\"]\npath = external.config\n",
        "[core]\nfsmonitor = /tmp/helper\n",
        "[core]\nhooksPath = /tmp/hooks\n",
        "[core]\nworktree = /tmp/other\n",
        "[core]\nbare = true\n",
        "[core]\nrepositoryformatversion = 1\n",
        "[core]\nfilemode = true\nFILEMODE = false\n",
        "[core]\nfilemode = true\n[CORE]\nfilemode = false\n",
        "[core]\nfilemode\n",
        "[core]\nfilemode = tr\\\nue\n",
        "[filter \"driver\"]\nclean = /tmp/helper\n",
        "[extensions]\nworktreeConfig = true\n",
        "[remote \"origin\"]\npromisor = true\n",
        "[remote \"origin\"]\npartialCloneFilter = blob:none\n",
        "[remote \"origin\"]\nurl = ext::/tmp/helper\n",
        "[remote \"origin\"]\nurl = custom::address\n",
        "[remote \"origin\"]\nurl = custom://address\n",
        "[url \"ssh://example.com/\"]\ninsteadOf = test:\n",
        "[unknown]\nvalue = true\n",
        "[core]\nbare = false\0\n",
    ])
    func unsupportedConfigurationRevokesAndCannotBeApproved(config: String) throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(trust.approve(repository, duration: .persistent))
        try Data(config.utf8).write(to: git.appendingPathComponent("config"))
        let unsupported = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(unsupported.fingerprint == nil)
        #expect(!trust.isTrusted(unsupported))
        #expect(!trust.isTrusted(repository))
        #expect(!trust.approve(unsupported, duration: .persistent))
        #expect(!trust.approve(repository, duration: .persistent))
        #expect(try trust.launch(for: repository) { true } == nil)
    }

    @Test(arguments: [
        "commondir", "config.worktree", "gitdir", "worktrees/example",
        "modules/example/config", "objects/info/alternates", "objects/info/http-alternates",
        "objects/pack/pack-example.promisor", "sharedindex.example"
    ])
    func externalAndUnsupportedMetadataPathsAreRejected(path: String) throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let path = git.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("external".utf8).write(to: path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
    }

    @Test
    func metadataMustBeOwnedOrdinaryFilesAndDirectories() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let external = root.appendingPathComponent("external")
        try Data("external".utf8).write(to: external)
        let entry = git.appendingPathComponent("objects/entry")
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint != nil)

        try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: external)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.removeItem(at: entry)
        try FileManager.default.linkItem(at: external, to: entry)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.removeItem(at: entry)
        try #require(mkfifo(entry.path, 0o600) == 0)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.removeItem(at: entry)
        try Data().write(to: entry)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: entry.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: entry.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint != nil)

        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow write", entry.path]
        try chmod.run()
        chmod.waitUntilExit()
        try #require(chmod.terminationStatus == 0)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
    }

    @Test
    func nestedGitfileCannotCauseExternalMetadataAccess() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("repo", isDirectory: true)
        _ = try createMetadata(in: root)
        let external = directory.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: external.appendingPathComponent("objects"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try #require(mkfifo(external.appendingPathComponent("HEAD").path, 0o600) == 0)
        // Ordinary work-tree symlinks are supported and never traversed.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link"), withDestinationURL: external
        )
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(repository.fingerprint != nil)
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(trust.approve(repository, duration: .persistent))

        let marker = nested.appendingPathComponent(".git")
        try Data("gitdir: \(external.path)\n".utf8).write(to: marker)
        #expect(try trust.launch(for: repository) { true } == nil)
        #expect(!trust.isTrusted(repository))
        let unsupported = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(unsupported.fingerprint == nil)
        #expect(!trust.approve(unsupported, duration: .session))
        #expect(GitStatusReader.readStatus(root: root, trustStore: trust) == nil)

        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: external)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.removeItem(at: marker)
        #expect(GitRepositoryIdentity.discover(near: root) == repository)

        // The directory walk also rejects directories other users could
        // populate with nested markers after validation.
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: nested.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
    }

    @Test
    func sharedWritableAncestorIsRejected() throws {
        let parent = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("repo", isDirectory: true)
        _ = try createMetadata(in: root)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: parent.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: parent.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: root.path)
        #expect(GitRepositoryIdentity.discover(near: root)?.fingerprint == nil)
    }

    @Test(.enabled(if: VerifiedGitExecutable.locate() != nil))
    func trustedOrdinaryRepositoryReturnsActualStatus() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try #require(VerifiedGitExecutable.locate())
        let initProcess = Process()
        initProcess.executableURL = executable.url
        initProcess.arguments = ["init", "--quiet", "--template=", "--initial-branch=main"]
        initProcess.currentDirectoryURL = root
        initProcess.environment = [
            "HOME": "/dev/null", "XDG_CONFIG_HOME": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/dev/null", "LC_ALL": "C"
        ]
        try initProcess.run()
        initProcess.waitUntilExit()
        try #require(initProcess.terminationStatus == 0)
        let untracked = root.appendingPathComponent("untracked.txt")
        try Data("hello\n".utf8).write(to: untracked)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(trust.approve(repository, duration: .session))
        let status = try #require(GitStatusReader.readStatus(root: root, trustStore: trust))
        await MainActor.run {
            #expect(status.branch == "main")
            #expect(status.status(for: untracked) == .untracked)
        }
    }

    @Test
    func launchRechecksTrustBeforeStartingAnyProcess() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        let marker = root.appendingPathComponent("executed")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
        process.arguments = [marker.path]
        #expect(try trust.launch(for: repository) { try process.run(); return true } == nil)
        #expect(trust.approve(repository, duration: .persistent))
        try Data("[core]\n\tbare = false\n".utf8).write(to: git.appendingPathComponent("config"))
        #expect(try trust.launch(for: repository) { try process.run(); return true } == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let changed = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(trust.approve(changed, duration: .persistent))
        #expect(try trust.launch(for: changed) { try process.run(); return true } == true)
        process.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func sessionApprovalExpiresWithStoreAndFingerprintChangesClearBothDurations() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let git = try createMetadata(in: root)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionTrust = GitRepositoryTrustStore(defaults: defaults)
        #expect(sessionTrust.approve(repository, duration: .session))
        #expect(sessionTrust.isTrusted(repository))
        #expect((defaults.dictionary(forKey: "trustedGitRepositories.v3") as? [String: String] ?? [:]).isEmpty)
        #expect(!GitRepositoryTrustStore(defaults: defaults).isTrusted(repository))

        #expect(sessionTrust.approve(repository, duration: .persistent))
        #expect(sessionTrust.isTrusted(repository))
        #expect(GitRepositoryTrustStore(defaults: defaults).isTrusted(repository))

        #expect(sessionTrust.approve(repository, duration: .session))
        #expect((defaults.dictionary(forKey: "trustedGitRepositories.v3") as? [String: String] ?? [:]).isEmpty)
        #expect(!GitRepositoryTrustStore(defaults: defaults).isTrusted(repository))

        try Data("[core]\n\tbare = false\n".utf8).write(to: git.appendingPathComponent("config"))
        let sessionChanged = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(!sessionTrust.isTrusted(sessionChanged))
        #expect((defaults.dictionary(forKey: "trustedGitRepositories.v3") as? [String: String] ?? [:]).isEmpty)
        #expect(!GitRepositoryTrustStore(defaults: defaults).isTrusted(sessionChanged))

        #expect(sessionTrust.approve(sessionChanged, duration: .persistent))
        try Data("[core]\n\tfilemode = true\n".utf8).write(to: git.appendingPathComponent("config"))
        let persistentChanged = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(!sessionTrust.isTrusted(persistentChanged))
        #expect((defaults.dictionary(forKey: "trustedGitRepositories.v3") as? [String: String] ?? [:]).isEmpty)

        #expect(sessionTrust.approve(persistentChanged, duration: .session))
        sessionTrust.revoke(root: persistentChanged.root)
        #expect(!sessionTrust.isTrusted(persistentChanged))
        #expect(sessionTrust.approve(persistentChanged, duration: .persistent))
        sessionTrust.revoke(root: persistentChanged.root)
        #expect(!sessionTrust.isTrusted(persistentChanged))
        #expect(sessionTrust.approve(persistentChanged, duration: .persistent))
        sessionTrust.revokeAll()
        #expect(!sessionTrust.isTrusted(persistentChanged))
        #expect(!GitRepositoryTrustStore(defaults: defaults).isTrusted(persistentChanged))
    }

    @Test
    func legacyPersistentApprovalsAreDiscarded() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try createMetadata(in: root)
        let repository = try #require(GitRepositoryIdentity.discover(near: root))
        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fingerprint = try #require(repository.fingerprint)
        defaults.set([repository.root.path: fingerprint], forKey: "trustedGitRepositories.v1")
        defaults.set([repository.root.path: fingerprint], forKey: "trustedGitRepositories.v2")

        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(!trust.isTrusted(repository))
        #expect(defaults.object(forKey: "trustedGitRepositories.v1") == nil)
        #expect(defaults.object(forKey: "trustedGitRepositories.v2") == nil)
        #expect((defaults.dictionary(forKey: "trustedGitRepositories.v3") as? [String: String] ?? [:]).isEmpty)
    }

    @Test
    func statusOutputIsBoundedByBytesAndRecords() throws {
        let output = Data("? first\0? second\0".utf8)
        func read(maxBytes: Int, maxRecords: Int) throws -> Data? {
            let pipe = Pipe()
            defer { try? pipe.fileHandleForReading.close() }
            try pipe.fileHandleForWriting.write(contentsOf: output)
            try pipe.fileHandleForWriting.close()
            return GitStatusReader.readStatusOutput(from: pipe.fileHandleForReading,
                                                    deadline: .now() + .seconds(2), cancellation: nil,
                                                    maxBytes: maxBytes, maxRecords: maxRecords)
        }
        #expect(try read(maxBytes: output.count, maxRecords: 2) == output)
        #expect(try read(maxBytes: output.count - 1, maxRecords: 2) == nil)
        #expect(try read(maxBytes: output.count, maxRecords: 1) == nil)
    }

    @Test
    func statusOutputReturnsAtDeadlineWithWriterStillOpen() throws {
        // An open writer models an inherited descriptor that outlives Git.
        let pipe = Pipe()
        defer {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data("? first\0".utf8))
        let output = GitStatusReader.readStatusOutput(from: pipe.fileHandleForReading,
                                                      deadline: .now() + .milliseconds(100), cancellation: nil)
        #expect(output == nil)
    }

    @Test
    func statusOutputCanBeCancelledWithWriterStillOpen() {
        let pipe = Pipe()
        defer {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        let cancellation = GitStatusCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) {
            cancellation.cancel()
        }
        let deadline = DispatchTime.now() + .seconds(3)
        let output = GitStatusReader.readStatusOutput(from: pipe.fileHandleForReading,
                                                      deadline: deadline, cancellation: cancellation)
        #expect(output == nil)
        #expect(cancellation.isCancelled)
        #expect(DispatchTime.now() < deadline)
    }

    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-git-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func createMetadata(in root: URL) throws -> URL {
        let git = root.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: git.appendingPathComponent("objects", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: git.appendingPathComponent("refs", isDirectory: true),
                                                withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        try Data("[core]\n\trepositoryformatversion = 0\n".utf8).write(to: git.appendingPathComponent("config"))
        return git
    }
}
#endif
