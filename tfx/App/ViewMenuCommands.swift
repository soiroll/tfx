#if os(macOS)
import SwiftUI

/// `View` menu commands for layout-related toggles and the split swap.
///
/// Toggles bind directly to `@PortableStorage`, so the menu and the toolbar
/// controls in `TerminalFileManagerUtilityControls` stay in sync without
/// extra plumbing. The swap action posts a notification observed by
/// `TerminalFileManagerView`, because it needs access to the per-pane
/// `FileBrowserModel` instances that live on the view, not in defaults.
struct ViewMenuCommands: Commands {
    @PortableStorage("TerminalFileManager.isPreviewVisible") private var isPreviewVisible = true
    @PortableStorage("TerminalFileManager.isSplitViewVisible") private var isSplitViewVisible = false
    @PortableStorage("TerminalFileManager.isHorizontalSplitVisible") private var isHorizontalSplitVisible = false
    @PortableStorage("TerminalFileManager.isTerminalPaneVisible") private var isTerminalPaneVisible = false
    @PortableStorage("TerminalFileManager.isFolderTreeVisible") private var isFolderTreeVisible = true
    @ObservedObject var shortcutStore: ShortcutStore

    var body: some Commands {
        CommandMenu("View") {
            Toggle("Show Folder Tree", isOn: $isFolderTreeVisible)
                .keyboardShortcut(shortcutStore.info(.toggleFolderTree))

            Toggle("Show Preview Pane", isOn: $isPreviewVisible)
                .keyboardShortcut(shortcutStore.info(.togglePreview))

            Toggle("Split Vertically", isOn: Binding(
                get: { isSplitViewVisible },
                set: { NotificationCenter.default.post(name: .terminalFileManagerSetSplitVisibility, object: $0) }
            ))
                .keyboardShortcut(shortcutStore.info(.toggleSplit))

            Toggle("Split Horizontally", isOn: Binding(get: { isHorizontalSplitVisible }, set: {
                NotificationCenter.default.post(name: .terminalFileManagerSetHorizontalSplitVisibility, object: $0)
            }))
                .keyboardShortcut(shortcutStore.info(.toggleHorizontalSplit))

            Toggle("Built-in Terminal Pane", isOn: $isTerminalPaneVisible)
                .keyboardShortcut(shortcutStore.info(.toggleTerminalPane))

            Button("Focus Built-in Terminal") {
                NotificationCenter.default.post(name: .terminalFileManagerFocusTerminalPane, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.focusTerminalPane))

            Button("Focus File Pane") {
                NotificationCenter.default.post(name: .terminalFileManagerFocusFilePane, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.focusFilePane))

            Divider()

            Button("Swap Left and Right Panes") {
                NotificationCenter.default.post(name: .terminalFileManagerSwapPanes, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.swapPanes))
            .disabled(!isSplitViewVisible)

            Divider()

            Button("New Tab") {
                NotificationCenter.default.post(name: .terminalFileManagerNewTab, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.newTab))

            Button("Close Tab") {
                NotificationCenter.default.post(name: .terminalFileManagerCloseTab, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.closeTab))

            Button("Previous Tab") {
                NotificationCenter.default.post(name: .terminalFileManagerPreviousTab, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.previousTab))

            Button("Next Tab") {
                NotificationCenter.default.post(name: .terminalFileManagerNextTab, object: nil)
            }
            .keyboardShortcut(shortcutStore.info(.nextTab))
        }
    }
}

#endif
