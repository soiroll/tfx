#if os(macOS)
import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import tfx

@Suite("Portable preferences")
struct PortablePreferencesTests {
    private let previewKey = "TerminalFileManager.isPreviewVisible"
    private let widthKey = "TerminalFileManager.previewWidth"
    private let directoryKey = "TerminalFileManager.leftDirectory"
    private let pinsKey = "TerminalFileManager.pinnedFolders"
    private let tabsKey = "TerminalFileManager.leftTabs"
    private let frameKey = "NSWindow Frame TerminalFileManagerWindow"

    private struct Fixture {
        let directory: URL
        let defaults: UserDefaults
        let suite: String

        var fileURL: URL { directory.appendingPathComponent("state.plist") }

        func store() -> PortablePreferences {
            PortablePreferences(fileURL: fileURL, legacyDefaults: defaults, legacyDomainName: suite)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func fixture() throws -> Fixture {
        let suite = "tfx-portable-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return Fixture(directory: directory, defaults: defaults, suite: suite)
    }

    private final class InterruptedCopyFileManager: FileManager, @unchecked Sendable {
        override func copyItem(at srcURL: URL, to dstURL: URL) throws {
            try Data("partial".utf8).write(to: dstURL)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    @Test
    func failedConfigurationCopyIsNotPublishedAndCanBeRetried() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let source = fixture.directory.appendingPathComponent("old")
        let destination = fixture.directory.appendingPathComponent("new")
        try PortablePaths.ensureDirectory(at: source)
        try Data("complete".utf8).write(to: source.appendingPathComponent("config.toml"))
        #expect(throws: (any Error).self) {
            try PortablePaths.migrateConfiguration(from: source, to: destination,
                                                   fileManager: InterruptedCopyFileManager())
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        try PortablePaths.migrateConfiguration(from: source, to: destination)
        #expect(try String(contentsOf: destination.appendingPathComponent("config.toml"), encoding: .utf8) == "complete")
    }

    @Test
    func importsSiblingStateIntoMissingParentAndPreservesNewState() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let old = fixture.directory.appendingPathComponent("old.plist")
        try PropertyListSerialization.data(fromPropertyList: [widthKey: 451.0, "approvedUserCommands.v1": ["x": "y"]], format: .binary, options: 0).write(to: old)
        let destination = fixture.directory.appendingPathComponent("new/state.plist")
        let store = PortablePreferences(fileURL: destination, legacyFileURL: old,
                                        legacyDefaults: fixture.defaults, legacyDomainName: fixture.suite)
        #expect(store.double(forKey: widthKey) == 451)
        #expect(FileManager.default.fileExists(atPath: old.path))
        let objects = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: destination), format: nil) as? [String: Any])
        #expect(objects["approvedUserCommands.v1"] == nil)
        store.set(500.0, forKey: widthKey)
        let restored = PortablePreferences(fileURL: destination, legacyFileURL: old)
        #expect(restored.double(forKey: widthKey) == 500)
    }

    @Test
    func configurationMigrationPreservesDestinationAndCopiesScriptsIndependently() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let source = fixture.directory.appendingPathComponent("old")
        let destination = fixture.directory.appendingPathComponent("new")
        try PortablePaths.ensureDirectory(at: source)
        try PortablePaths.ensureDirectory(at: destination)
        try Data("old".utf8).write(to: source.appendingPathComponent("config.toml"))
        try Data("new".utf8).write(to: destination.appendingPathComponent("config.toml"))
        try FileManager.default.createDirectory(at: source.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try Data("script".utf8).write(to: source.appendingPathComponent("scripts/run.sh"))
        try PortablePaths.migrateConfiguration(from: source, to: destination)
        #expect(try String(contentsOf: destination.appendingPathComponent("config.toml"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: destination.appendingPathComponent("scripts/run.sh"), encoding: .utf8) == "script")
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent("config.toml").path))
    }

    @Test
    func migrationPreservesUITypesAndExcludesApprovals() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let tabData = Data([1, 2, 3])
        let frame = "100 200 900 700 0 0 1440 900 "
        defaults.set(false, forKey: previewKey)
        defaults.set(320.5, forKey: widthKey)
        defaults.set("/tmp", forKey: directoryKey)
        defaults.set(["/tmp", "/Users"], forKey: pinsKey)
        defaults.set(tabData, forKey: tabsKey)
        defaults.set(frame, forKey: frameKey)
        defaults.set(["/repo": "approval"], forKey: "trustedGitRepositories.v2")
        defaults.set(["command": "approval"], forKey: "approvedUserCommands.v1")

        _ = fixture.store()
        let restored = fixture.store()
        #expect(restored.object(forKey: previewKey) as? Bool == false)
        #expect(restored.double(forKey: widthKey) == 320.5)
        #expect(restored.string(forKey: directoryKey) == "/tmp")
        #expect(restored.stringArray(forKey: pinsKey) == ["/tmp", "/Users"])
        #expect(restored.data(forKey: tabsKey) == tabData)
        #expect(restored.string(forKey: frameKey) == frame)
        let objects = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.fileURL), format: nil) as? [String: Any]
        )
        #expect(Set(objects.keys) == Set([previewKey, widthKey, directoryKey, pinsKey, tabsKey, frameKey]))
        #expect(defaults.dictionary(forKey: "trustedGitRepositories.v2")?["/repo"] as? String == "approval")
        #expect(defaults.dictionary(forKey: "approvedUserCommands.v1")?["command"] as? String == "approval")
        let permissions = try FileManager.default.attributesOfItem(atPath: fixture.fileURL.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test
    func existingFileWinsAndMissingKeysAreNotMigratedAgain() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store()
        store.set(false, forKey: previewKey)
        fixture.defaults.set(true, forKey: previewKey)
        fixture.defaults.set("/from-legacy", forKey: directoryKey)

        let restored = fixture.store()
        #expect(restored.object(forKey: previewKey) as? Bool == false)
        #expect(restored.string(forKey: directoryKey) == nil)

        restored.set(nil, forKey: previewKey)
        #expect(fixture.store().object(forKey: previewKey) == nil)
        #expect(fixture.defaults.bool(forKey: previewKey))
    }

    @Test
    func separateCopiesHaveIndependentStateAndRejectOtherKeys() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let first = fixture.store()
        let second = PortablePreferences(
            fileURL: fixture.directory.appendingPathComponent("another-state.plist"),
            legacyDefaults: fixture.defaults,
            legacyDomainName: fixture.suite
        )
        first.set(false, forKey: previewKey)
        first.set(["/repo": "approval"], forKey: "trustedGitRepositories.v2")
        #expect(first.object(forKey: "trustedGitRepositories.v2") == nil)
        #expect(second.object(forKey: previewKey) == nil)
        #expect(fixture.defaults.object(forKey: previewKey) == nil)
    }

    @Test
    func staleStoresMergeUnrelatedUpdates() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let first = fixture.store()
        let second = fixture.store()
        first.set(false, forKey: previewKey)
        second.set(420.5, forKey: widthKey)
        let restored = fixture.store()
        #expect(restored.object(forKey: previewKey) as? Bool == false)
        #expect(restored.double(forKey: widthKey) == 420.5)
        #expect(second.object(forKey: previewKey) as? Bool == false)
    }

    @Test
    func corruptFileStaysIntactWhileMemoryRemainsUsable() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let corruptData = Data("broken plist".utf8)
        try corruptData.write(to: fixture.fileURL)
        fixture.defaults.set(true, forKey: previewKey)

        let store = fixture.store()
        #expect(store.object(forKey: previewKey) == nil)
        store.set(false, forKey: previewKey)
        #expect(store.object(forKey: previewKey) as? Bool == false)
        #expect(try Data(contentsOf: fixture.fileURL) == corruptData)
        #expect(fixture.defaults.bool(forKey: previewKey))
    }

    @Test
    func stateSymlinkIsNeverFollowedOrOverwritten() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let target = fixture.directory.appendingPathComponent("target.plist")
        let original = try PropertyListSerialization.data(
            fromPropertyList: [previewKey: false], format: .binary, options: 0
        )
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: fixture.fileURL, withDestinationURL: target)

        let store = fixture.store()
        #expect(store.object(forKey: previewKey) == nil)
        store.set(true, forKey: previewKey)
        #expect(store.bool(forKey: previewKey))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.fileURL.path) == target.path)
        #expect(try Data(contentsOf: target) == original)
    }

    @Test
    func fifoStateIsRejectedWithoutOpeningForBlockingRead() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        try #require(mkfifo(fixture.fileURL.path, S_IRUSR | S_IWUSR) == 0)
        let store = fixture.store()
        store.set(true, forKey: previewKey)
        #expect(store.bool(forKey: previewKey))
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.fileURL.path)
        #expect(attributes[.type] as? FileAttributeType != .typeRegular)
    }

    @Test
    func noOpWritesKeepFileAndUnknownKeysIntact() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let objects: [String: Any] = [previewKey: false, "futureUIKey": "future"]
        let original = try PropertyListSerialization.data(fromPropertyList: objects, format: .xml, options: 0)
        try original.write(to: fixture.fileURL)
        let store = fixture.store()
        #expect(store.object(forKey: "futureUIKey") == nil)
        store.set(false, forKey: previewKey)
        #expect(try Data(contentsOf: fixture.fileURL) == original)
        store.set(true, forKey: previewKey)
        let changed = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.fileURL), format: nil) as? [String: Any]
        )
        #expect(Set(changed.keys) == Set([previewKey]))
    }

    @Test
    func pendingWritesRetryAfterLockFailure() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let lockURL = fixture.fileURL.appendingPathExtension("lock")
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
        fixture.defaults.set("/legacy", forKey: directoryKey)

        let store = fixture.store()
        store.set(false, forKey: previewKey)
        #expect(store.object(forKey: previewKey) as? Bool == false)
        #expect(!FileManager.default.fileExists(atPath: fixture.fileURL.path))
        try FileManager.default.removeItem(at: lockURL)

        store.set(320.5, forKey: widthKey)
        let restored = fixture.store()
        #expect(restored.object(forKey: previewKey) as? Bool == false)
        #expect(restored.double(forKey: widthKey) == 320.5)
        #expect(restored.string(forKey: directoryKey) == "/legacy")
    }

    @Test
    func heldLockDoesNotBlockIndefinitelyAndPendingStateRetries() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store()
        let lockURL = fixture.fileURL.appendingPathExtension("lock")
        let descriptor = open(lockURL.path, O_RDWR | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let start = ContinuousClock.now
        store.set(true, forKey: previewKey)
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(store.bool(forKey: previewKey))
        try #require(flock(descriptor, LOCK_UN) == 0)

        store.set(420.5, forKey: widthKey)
        let restored = fixture.store()
        #expect(restored.bool(forKey: previewKey))
        #expect(restored.double(forKey: widthKey) == 420.5)
    }

    @Test
    func windowFrameRestoresOnceFromPortableState() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let originalFrame = window.frame
        store.set(window.frameDescriptor, forKey: frameKey)
        window.setContentSize(NSSize(width: 250, height: 200))

        WindowFrameAutosaver.restoreFrameIfNeeded(on: window, name: "TerminalFileManagerWindow", store: store)
        #expect(window.frame.size == originalFrame.size)

        window.setContentSize(NSSize(width: 300, height: 220))
        let changedFrame = window.frame
        WindowFrameAutosaver.restoreFrameIfNeeded(on: window, name: "TerminalFileManagerWindow", store: store)
        #expect(window.frame == changedFrame)
    }

    @Test
    func storageBindingsShareValueWithDirectWrites() throws {
        let fixture = try fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store()
        let first = PortableStorage(wrappedValue: true, previewKey, store: store)
        let second = PortableStorage(wrappedValue: true, previewKey, store: store)
        #expect(first.wrappedValue)
        #expect(second.wrappedValue)

        first.projectedValue.wrappedValue = false
        #expect(!second.wrappedValue)
        #expect(store.object(forKey: previewKey) as? Bool == false)

        store.set(true, forKey: previewKey)
        #expect(first.wrappedValue)
        #expect(second.wrappedValue)
    }
}
#endif
