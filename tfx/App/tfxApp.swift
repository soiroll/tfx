//
//  tfxApp.swift
//  tfx
//
//  Created by 福寄典明 on 2026/04/26.
//

import SwiftUI
#if os(macOS)
import AppKit
import Darwin
#endif

@main
struct tfxApp: App {
#if os(macOS)
    @NSApplicationDelegateAdaptor(AppOpenDirectoryDelegate.self) private var appDelegate
    /// App-wide design store. Held here so every file pane shares the same
    /// tokens through the SwiftUI environment.
    @StateObject private var designStore = DesignStore()
    @StateObject private var shortcutStore = ShortcutStore()
    @StateObject private var userCommandStore = UserCommandStore()
    @StateObject private var previewConfigurationStore = PreviewConfigurationStore()
    @StateObject private var configFileWatcher = ConfigFileWatcher()
#endif

    init() {
#if os(macOS)
        let launchArguments = AppLaunchArguments.parse()
        if launchArguments.shouldPrintHelp {
            print(AppLaunchArguments.helpText)
            Darwin.exit(0)
        }
        if launchArguments.shouldPrintVersion {
            print(AppLaunchArguments.versionString())
            Darwin.exit(0)
        }
        if !launchArguments.requestsNewWindow {
            let directory = launchArguments.initialDirectory
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
            // Inside a tfx built-in terminal: reuse that tfx, like
            // `open -a` does. Anywhere else this returns false and
            // a window opens as usual.
            if AppOpenDirectoryForwarding.forwardToHost(directory) {
                Darwin.exit(0)
            }
        }
#endif
    }

#if os(macOS)
    /// All stores see the same version of the file, including read failures.
    /// Each store still validates its own section and handles its own errors.
    private func reloadConfiguration() {
        let source = Result { try DesignConfigurationLoader.loadSource() }
        designStore.reload(source: source)
        shortcutStore.reload(source: source)
        userCommandStore.reload(source: source)
        previewConfigurationStore.reload(source: source)
        NotificationCenter.default.post(name: VimConfiguration.reloadNotification, object: nil)
    }
#endif

    var body: some Scene {
        // `Window` (not `WindowGroup`) — tfx is a single-window
        // app. `WindowGroup` on macOS treats every incoming
        // file URL as a candidate document and can spawn a
        // brand-new window for it, racing the existing window
        // that's about to receive the URL through
        // `AppOpenDirectoryDelegate.handleOpenDocumentsEvent`. With
        // a zsh alias `alias tfx='open -a tfx "$PWD"'` the user
        // could end up with two windows after a single `tfx`
        // invocation. `Window` guarantees one scene and routes
        // every file-URL open through the existing window.
        Window("tfx", id: "main") {
            ContentView()
#if os(macOS)
                .environmentObject(designStore)
                .environmentObject(shortcutStore)
                .environmentObject(userCommandStore)
                .environmentObject(previewConfigurationStore)
                // File URLs are delivered through
                // `AppOpenDirectoryDelegate.handleOpenDocumentsEvent`
                // (the AppKit application-delegate path). SwiftUI's
                // `.onOpenURL` modifier ALSO fires for file URLs on
                // macOS, which used to invoke
                // `AppOpenDirectoryRouter.shared.open` a second time
                // and re-fire `openRequestedDirectoryIfNeeded` for
                // the same directory. The `navigate(to:)` guard made
                // that second call a visible no-op, but the duplicate
                // republish was real work — kill the SwiftUI hook so
                // the delegate is the single entry point.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    reloadConfiguration()
                }
                // Live config reload: watch config.toml so shortcut,
                // color, opacity, font, command, and preview settings
                // apply as soon as the file is saved — no need to
                // switch away from and back to the app (the
                // `didBecomeActive` reload above still covers editors
                // that bypass the watched path, e.g. saves via SMB).
                // Startup settings (`[startup]`) intentionally keep
                // their launch-time semantics.
                .onAppear {
                    configFileWatcher.start {
                        reloadConfiguration()
                    }
                }
#endif
        }
#if os(macOS)
        .restorationBehavior(.disabled)
        .commands {
            ConfigMenuCommands(shortcutStore: shortcutStore)
            ViewMenuCommands(shortcutStore: shortcutStore)
            DeveloperMenuCommands()
        }
#endif
    }
}
