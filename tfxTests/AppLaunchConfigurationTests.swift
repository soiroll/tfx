#if os(macOS)
import Foundation
import Testing
@testable import tfx

@Suite("AppLaunchConfiguration")
struct AppLaunchConfigurationTests {
    @Test
    func parsesTerminalAndOpenWithConfiguration() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [startup]
        layout = "split"
        rightFolder = "~/Downloads"
        rightFolders = ["~/Downloads", "~/Documents"]

        [terminal]
        app = "/Applications/iTerm.app"

        [openWith]
        md = "com.microsoft.VSCode"
        pdf = "/Applications/Preview.app"
        ".tar.gz" = "com.example.ArchiveApp"
        """)

        #expect(configuration.startupLayout == .split)
        #expect(configuration.startupRightFolder?.path == NSString(string: "~/Downloads").expandingTildeInPath)
        #expect(configuration.startupRightFolders.map(\.path) == [
            NSString(string: "~/Downloads").expandingTildeInPath,
            NSString(string: "~/Documents").expandingTildeInPath,
        ])
        #expect(configuration.startupRightFolderURLs.map(\.path) == configuration.startupRightFolders.map(\.path))
        #expect(configuration.terminalApplication == .path(URL(fileURLWithPath: "/Applications/iTerm.app")))
        #expect(configuration.openWithApplications["md"] == .bundleIdentifier("com.microsoft.VSCode"))
        #expect(configuration.openWithApplications["pdf"] == .path(URL(fileURLWithPath: "/Applications/Preview.app")))
        #expect(configuration.openWithApplications["tar.gz"] == .bundleIdentifier("com.example.ArchiveApp"))
    }

    @Test
    func ignoresUserCommandsWithMultilineScripts() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [startup]
        layout = "split"

        [[commands]]
        name = "swift run"
        run = '''
        cd {dir}
        swift run
        '''
        extensions = ["xcodeproj"]
        target = "folder"
        terminal = true
        """)

        #expect(configuration.startupLayout == .split)
    }

    @Test
    func parsesStartupRestoreLayout() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [startup]
        layout = "restore"
        """)

        #expect(configuration.startupLayout == .restore)
    }

    @Test
    func configuredStartupDirectoryKeepsProtectedUserFolder() {
        let downloads = URL(fileURLWithPath: NSString(string: "~/Downloads").expandingTildeInPath)
            .standardizedFileURL

        #expect(TerminalFileManagerView.startupDirectory(downloads) == downloads)
    }

    @Test
    func configuredStartupTabsKeepMultipleProtectedUserFolders() throws {
        let folders = ["~/Downloads", "~/Documents"].map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath).standardizedFileURL
        }
        let tabs = try #require(TerminalFileManagerView.startupTabs(folders))

        #expect(tabs.tabs.map(\.directory) == folders)
        #expect(tabs.activeDirectory == folders[0])
    }

    @Test
    func restoredTabsPreserveOrderAndOriginalActivePosition() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first", isDirectory: true).standardizedFileURL
        let second = directory.appendingPathComponent("second", isDirectory: true).standardizedFileURL
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let missing = directory.appendingPathComponent("missing", isDirectory: true)
        let key = "TerminalFileManager.leftTabs"
        let store = PortablePreferences(fileURL: directory.appendingPathComponent("state.plist"), legacyDomainName: nil)

        // Duplicate paths represent distinct tabs. A missing tab before the
        // active position must not shift the active selection to the last tab.
        let paths = [missing, first, second, first]
        store.set(try JSONSerialization.data(withJSONObject: ["paths": paths.map(\.path), "activeIndex": 2]), forKey: key)
        let restored = TerminalFileManagerView.restoredTabs(forKey: key, fallback: directory, store: store)

        #expect(restored.tabs.map(\.directory) == [first, second, first])
        #expect(restored.activeIndex == 1)
        #expect(restored.activeDirectory == second)
        #expect(Set(restored.tabs.map(\.id)).count == 3)

        // If the active tab is unavailable, the nearest surviving original
        // position wins, preferring the earlier one when distances match.
        store.set(try JSONSerialization.data(withJSONObject: ["paths": [first, missing, second].map(\.path), "activeIndex": 1]), forKey: key)
        let nearest = TerminalFileManagerView.restoredTabs(forKey: key, fallback: directory, store: store)
        #expect(nearest.activeDirectory == first)

        store.set(try JSONSerialization.data(withJSONObject: ["paths": [missing.path, ""], "activeIndex": 1]), forKey: key)
        let fallback = TerminalFileManagerView.restoredTabs(forKey: key, fallback: directory, store: store)
        #expect(fallback.tabs.count == 1)
        #expect(fallback.activeDirectory == directory.standardizedFileURL)
    }

    @Test
    func startupTabsRestoreSavedStateAndHonorExplicitFolders() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first", isDirectory: true).standardizedFileURL
        let second = directory.appendingPathComponent("second", isDirectory: true).standardizedFileURL
        let explicit = directory.appendingPathComponent("explicit", isDirectory: true).standardizedFileURL
        for folder in [first, second, explicit] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let store = PortablePreferences(fileURL: directory.appendingPathComponent("state.plist"), legacyDomainName: nil)
        let snapshot = try JSONSerialization.data(withJSONObject: ["paths": [first.path, second.path], "activeIndex": 1])
        for key in ["TerminalFileManager.leftTabs", "TerminalFileManager.rightTabs"] {
            store.set(snapshot, forKey: key)
        }

        let restored = TerminalFileManagerView.startupLeftTabs(initialDirectory: nil, fallback: directory, store: store)
        #expect(restored.tabs.map(\.directory) == [first, second])
        #expect(restored.activeDirectory == second)

        let launched = TerminalFileManagerView.startupLeftTabs(initialDirectory: explicit, fallback: directory, store: store)
        #expect(launched.tabs.map(\.directory) == [explicit])
        #expect(launched.activeDirectory == explicit)

        var configuration = AppLaunchConfiguration.default
        configuration.startupRightFolders = [explicit]
        configuration.startupLayout = .restore
        let restoredRight = TerminalFileManagerView.startupRightTabs(
            configuration: configuration, fallback: directory, leftDirectory: first, store: store
        )
        #expect(restoredRight.tabs.map(\.directory) == [first, second])
        #expect(restoredRight.activeDirectory == second)

        configuration.startupLayout = .split
        let configuredRight = TerminalFileManagerView.startupRightTabs(
            configuration: configuration, fallback: directory, leftDirectory: first, store: store
        )
        #expect(configuredRight.tabs.map(\.directory) == [explicit])
        #expect(configuredRight.activeDirectory == explicit)

        configuration.startupRightFolders = [directory.appendingPathComponent("missing")]
        let unavailableRight = TerminalFileManagerView.startupRightTabs(
            configuration: configuration, fallback: directory, leftDirectory: first, store: store
        )
        #expect(unavailableRight.activeDirectory == second)

        configuration.startupLayout = .single
        let hiddenRight = TerminalFileManagerView.startupRightTabs(
            configuration: configuration, fallback: directory, leftDirectory: first, store: store
        )
        #expect(hiddenRight.tabs.map(\.directory) == [first])
    }

    @Test
    func rejectsInvalidStartupLayout() {
        #expect(throws: AppLaunchConfigurationError.self) {
            _ = try AppLaunchConfigurationLoader.parse("""
            version = 1

            [startup]
            layout = "previous"
            """)
        }
    }

    @Test
    func terminalBundleIdentifierIsUsedWhenAppIsOmitted() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [terminal]
        bundleIdentifier = "com.googlecode.iterm2"
        """)

        #expect(configuration.terminalApplication == .bundleIdentifier("com.googlecode.iterm2"))
    }

    @Test
    func appPathTakesPrecedenceOverTerminalBundleIdentifier() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [terminal]
        app = "/Applications/Ghostty.app"
        bundleIdentifier = "com.googlecode.iterm2"
        """)

        #expect(configuration.terminalApplication == .path(URL(fileURLWithPath: "/Applications/Ghostty.app")))
    }

    @Test
    func extensionLookupIsCaseInsensitive() throws {
        let configuration = try AppLaunchConfigurationLoader.parse("""
        version = 1

        [openWith]
        md = "com.microsoft.VSCode"
        """)

        #expect(configuration.application(forFile: URL(fileURLWithPath: "/tmp/README.MD")) == .bundleIdentifier("com.microsoft.VSCode"))
    }
}
#endif
