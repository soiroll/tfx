#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import tfx

@Suite("FolderTreeFileDrop")
struct FolderTreeFileDropTests {
    @Test
    func refusesDroppingItemOntoItself() {
        let folder = URL(fileURLWithPath: "/tmp/source", isDirectory: true)
        #expect(!FolderTreeFileDropDelegate.isValidTarget(folder, draggedURLs: [folder]))
    }

    @Test
    func refusesDroppingFolderIntoItsOwnDescendant() {
        let folder = URL(fileURLWithPath: "/tmp/source", isDirectory: true)
        let descendant = URL(fileURLWithPath: "/tmp/source/child/grandchild", isDirectory: true)
        #expect(!FolderTreeFileDropDelegate.isValidTarget(descendant, draggedURLs: [folder]))
    }

    @Test
    func allowsSiblingFolderTargetWithSharedNamePrefix() {
        // "/tmp/source-backup" must not be mistaken for a descendant of
        // "/tmp/source" by a naive string-prefix comparison.
        let folder = URL(fileURLWithPath: "/tmp/source", isDirectory: true)
        let sibling = URL(fileURLWithPath: "/tmp/source-backup", isDirectory: true)
        #expect(FolderTreeFileDropDelegate.isValidTarget(sibling, draggedURLs: [folder]))
    }

    @Test
    func allowsUnrelatedTarget() {
        let folder = URL(fileURLWithPath: "/tmp/a", isDirectory: true)
        let target = URL(fileURLWithPath: "/tmp/b", isDirectory: true)
        #expect(FolderTreeFileDropDelegate.isValidTarget(target, draggedURLs: [folder]))
    }

    @Test
    func sameVolumeDragDefaultsToMove() throws {
        let fileManager = FileManager.default
        let base = fileManager.temporaryDirectory
            .appendingPathComponent("tfx-tree-drop-\(UUID().uuidString)", isDirectory: true)
        let source = base.appendingPathComponent("source", isDirectory: true)
        let target = base.appendingPathComponent("target", isDirectory: true)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: base) }

        #expect(FolderTreeFileDropDelegate.defaultOperation(for: [source], target: target) == .move)
    }

    @Test
    func emptyDragListDefaultsToMove() {
        let target = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #expect(FolderTreeFileDropDelegate.defaultOperation(for: [], target: target) == .move)
    }
}

@Suite("ConfigFileEditor")
struct ConfigFileEditorTests {
    private func withStoredEditorPath(_ path: String?, body: (PortablePreferences) -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-editor-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "tfx-editor-test-\(UUID().uuidString)"
        let legacyDefaults = try #require(UserDefaults(suiteName: suite))
        defer { legacyDefaults.removePersistentDomain(forName: suite) }

        let preferences = PortablePreferences(
            fileURL: directory.appendingPathComponent("state.plist"),
            legacyDefaults: legacyDefaults,
            legacyDomainName: suite
        )
        preferences.set(path, forKey: ConfigFileEditor.editorDefaultsKey)
        body(preferences)
    }

    @Test
    func unsetEditorFallsBackToSystemDefault() throws {
        try withStoredEditorPath(nil) { preferences in
            #expect(ConfigFileEditor.configuredEditorURL(preferences: preferences) == nil)
        }
    }

    @Test
    func deletedEditorFallsBackToSystemDefault() throws {
        try withStoredEditorPath("/Applications/NoSuchEditor.app") { preferences in
            #expect(ConfigFileEditor.configuredEditorURL(preferences: preferences) == nil)
        }
    }

    @Test
    func existingEditorIsUsed() throws {
        let textEdit = "/System/Applications/TextEdit.app"
        try withStoredEditorPath(textEdit) { preferences in
            #expect(ConfigFileEditor.configuredEditorURL(preferences: preferences)?.path == textEdit)
        }
    }
}

@Suite("VolumeList")
struct VolumeListTests {
    @Test
    func loadVolumesIncludesRootVolume() {
        let volumes = VolumeListStore.loadVolumes()
        #expect(!volumes.isEmpty)

        let root = volumes.first { $0.url.path == "/" }
        #expect(root != nil)
        #expect((root?.totalCapacity ?? 0) > 0)
    }

    @Test
    func usedFractionStaysWithinBounds() {
        let volume = VolumeInfo(
            url: URL(fileURLWithPath: "/", isDirectory: true),
            name: "Macintosh HD",
            totalCapacity: 1_000,
            availableCapacity: 250,
            icon: NSImage()
        )
        #expect(volume.usedFraction == 0.75)

        let empty = VolumeInfo(
            url: URL(fileURLWithPath: "/", isDirectory: true),
            name: "Empty",
            totalCapacity: 0,
            availableCapacity: 0,
            icon: NSImage()
        )
        #expect(empty.usedFraction == 0)
    }
}
#endif
