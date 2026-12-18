#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("Git repository trust")
struct GitRepositoryTrustTests {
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
        #expect(trust.approve(repository))
        #expect(GitRepositoryTrustStore(defaults: defaults).isTrusted(repository))

        try Data("[core]\n\tfsmonitor = /tmp/example\n".utf8).write(to: git.appendingPathComponent("config"))
        let changed = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(changed.fingerprint != repository.fingerprint)
        #expect(!trust.isTrusted(changed))
        #expect(!trust.isTrusted(repository))
        #expect(!trust.approve(repository))
        #expect(trust.approve(changed))
        trust.revoke(root: changed.root)
        #expect(!trust.isTrusted(changed))
    }

    @Test
    func linkedWorktreeChangesAndIncludesInvalidateTrust() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let main = directory.appendingPathComponent("main", isDirectory: true)
        let common = try createMetadata(in: main)
        let worktree = directory.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let git = common.appendingPathComponent("worktrees/linked", isDirectory: true)
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try Data("gitdir: \(git.path)\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        try Data("../..\n".utf8).write(to: git.appendingPathComponent("commondir"))
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        let repository = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(repository.commonDirectory?.path == common.resolvingSymlinksInPath().path)
        #expect(repository.fingerprint != nil)

        let suite = "tfx-git-trust-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = GitRepositoryTrustStore(defaults: defaults)
        #expect(trust.approve(repository))
        try Data("[core]\n\tfsmonitor = false\n".utf8).write(to: git.appendingPathComponent("config.worktree"))
        let updated = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(!trust.isTrusted(updated))
        #expect(trust.approve(updated))
        try Data("[include]\n\tpath = external.config\n".utf8).write(to: common.appendingPathComponent("config"))
        let unsupported = try #require(GitRepositoryIdentity.discover(near: worktree))
        #expect(unsupported.fingerprint == nil)
        #expect(!trust.approve(unsupported))
        #expect(!trust.isTrusted(unsupported))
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
        #expect(try !trust.launch(process, for: repository))
        #expect(trust.approve(repository))
        try Data("[core]\n\tbare = false\n".utf8).write(to: git.appendingPathComponent("config"))
        #expect(try !trust.launch(process, for: repository))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let changed = try #require(GitRepositoryIdentity.discover(near: root))
        #expect(trust.approve(changed))
        #expect(try trust.launch(process, for: changed))
        process.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: marker.path))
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
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        try Data("[core]\n\trepositoryformatversion = 0\n".utf8).write(to: git.appendingPathComponent("config"))
        return git
    }
}
#endif
