#if os(macOS)
import AppKit
import Foundation

extension TerminalFileManagerView {
    var activePane: BrowserPaneID {
        get {
            BrowserPaneID(rawValue: activePaneRawValue) ?? .left
        }
        nonmutating set {
            if activePane != newValue && isQuickPreviewPresented && !quickPreviewCoversAllPanes {
                isQuickPreviewPresented = false
            }
            if activePane != newValue && !editorSession.owns(newValue) {
                editorSession.releaseFocus()
            }
            activePaneRawValue = newValue.rawValue
        }
    }

    var activeArea: ActiveArea {
        get {
            ActiveArea(rawValue: activeAreaRawValue) ?? .files
        }
        nonmutating set {
            if activeArea != newValue && isQuickPreviewPresented && !quickPreviewCoversAllPanes {
                isQuickPreviewPresented = false
            }
            if activeArea != newValue && newValue != .files {
                editorSession.releaseFocus()
            }
            activeAreaRawValue = newValue.rawValue
        }
    }

    var activeModel: FileBrowserModel {
        modelForPane(activePane)
    }

    func modelForPane(_ pane: BrowserPaneID) -> FileBrowserModel {
        switch pane {
        case .left: leftModel
        case .right: rightModel
        case .bottomLeft: bottomLeftModel
        case .bottomRight: bottomRightModel
        }
    }

    var model: FileBrowserModel {
        activeModel
    }

    static func restoredDirectory(forKey key: String, fallback: URL) -> URL {
        guard let path = PortablePreferences.shared.string(forKey: key), !path.isEmpty else {
            return fallback
        }

        let url = URL(fileURLWithPath: path)
        if let safeParent = safeRestorationParent(forPrivacyProtectedUserDirectory: url) {
            return safeParent
        }

        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return url
        }

        return fallback
    }

    private static func safeRestorationParent(forPrivacyProtectedUserDirectory url: URL) -> URL? {
        guard let protectedDirectory = PrivacyProtectedDirectories.enclosingProtectedDirectory(for: url) else {
            return nil
        }
        return protectedDirectory.deletingLastPathComponent().standardizedFileURL
    }

    var visiblePaneIDs: [BrowserPaneID] {
        BrowserPaneID.visiblePanes(
            verticalSplit: isSplitViewVisible,
            horizontalSplit: isHorizontalSplitVisible,
            activePane: activePane
        )
    }

    func reloadAllPanes() {
        visiblePaneIDs.forEach { modelForPane($0).reload() }
        activeModel.markFolderExpanded(activeModel.currentDirectory)
    }

    func setSplitViewVisible(_ visible: Bool) {
        guard isSplitViewVisible != visible else { return }
        changeFileSplit(visible: visible, vertical: true)
    }

    func setHorizontalSplitVisible(_ visible: Bool) {
        guard isHorizontalSplitVisible != visible else { return }
        changeFileSplit(visible: visible, vertical: false)
    }

    /// The active pane anchors any collapsed row or column. Surviving
    /// panes retain their models, tabs and IDs across layout changes.
    private func changeFileSplit(visible: Bool, vertical: Bool) {
        let oldPanes = visiblePaneIDs
        let newPanes = BrowserPaneID.visiblePanes(
            verticalSplit: vertical ? visible : isSplitViewVisible,
            horizontalSplit: vertical ? isHorizontalSplitVisible : visible,
            activePane: activePane
        )
        // Changing the split re-parents the in-pane native text view.
        // Confirm edits before removing the owner or rebuilding its view.
        if let owner = editorSession.paneID,
           !newPanes.contains(owner) || !editorCoversAllPanes {
            guard editorSession.close() else { return }
        }
        if vertical {
            fileSplitDragStart = nil
            if visible { fileSplitRatio = 0.5 }
        }

        if visible {
            for pane in newPanes where !oldPanes.contains(pane) {
                let source = vertical ? pane.oppositeColumn : pane.oppositeRow
                // Expansion to four always creates new tabs in both
                // panes. Two-pane mode retains the previous tabs, if any.
                initializeSplitPane(pane, from: source, replacesTabs: newPanes.count == 4)
            }
        } else {
            for pane in oldPanes where !newPanes.contains(pane) {
                let source = vertical ? pane.oppositeColumn : pane.oppositeRow
                let model = modelForPane(pane)
                model.cancelPendingNavigation()
                model.cancelInlineNameEdit()
                if oldPanes.count == 4 {
                    setTabs([], for: pane)
                    model.resetForSplit(from: modelForPane(source))
                    PortablePreferences.shared.set(nil, forKey: tabStorageKey(for: pane))
                    PortablePreferences.shared.set(nil, forKey: directoryStorageKey(for: pane))
                }
            }
        }

        if vertical {
            isSplitViewVisible = visible
        } else {
            isHorizontalSplitVisible = visible
        }
    }

    private func initializeSplitPane(_ pane: BrowserPaneID, from source: BrowserPaneID, replacesTabs: Bool) {
        let model = modelForPane(pane)
        let createsTabs = replacesTabs || tabs(for: pane).isEmpty
        model.resetForSplit(from: modelForPane(source), discardsHistory: createsTabs)
        if createsTabs {
            let tab = FilePaneTab(directory: model.currentDirectory)
            setTabs([tab], for: pane)
            setActiveTabID(tab.id, for: pane)
        } else {
            updateActiveTabDirectory(model.currentDirectory, for: pane)
        }
        persistTabs(for: pane)
        PortablePreferences.shared.set(model.currentDirectory.path, forKey: directoryStorageKey(for: pane))
    }

    func setTerminalPaneVisible(_ isVisible: Bool, focus: Bool = false) {
        let wasVisible = isTerminalPaneVisible
        isTerminalPaneVisible = isVisible
        guard isVisible else {
            // Hiding the pane no longer terminates the shell.
            // The PTY session keeps running in the background so
            // re-opening the pane shows the same shell with its
            // history, environment, and any long-running output
            // intact. The only paths that actually tear down the
            // session are the user typing `exit` / `logout` in
            // the shell (handled by the natural PTY exit →
            // `terminalExitRequestID` flow that just hides the
            // pane on top of an already-dead session) and the
            // app quitting (`BuiltInTerminalModel.deinit`).
            deactivateTerminalPaneIfNeeded()
            return
        }
        if !wasVisible {
            terminalModel.followDirectory(activeModel.currentDirectory)
        }
        if focus {
            activateTerminalPane()
        }
    }

    func toggleTerminalPane(focus: Bool = true) {
        setTerminalPaneVisible(!isTerminalPaneVisible, focus: focus)
    }

    func focusTerminalPane() {
        setTerminalPaneVisible(true, focus: true)
    }

    /// Move keyboard focus to the active file pane (left or
    /// right). Restores `.files` as the active area so arrow
    /// keys, return, and the configured shortcuts operate on
    /// the file list — useful after focus drifted into the
    /// search field, folder tree, or terminal.
    func focusFilePane() {
        activeArea = .files
        isSearchFocused = false
        isTerminalInputFocused = false
        if editorCoversAllPanes, let owner = editorSession.paneID {
            activePane = owner
        }
        if editorSession.owns(activePane) {
            editorSession.focus()
        } else {
            editorSession.releaseFocus()
            activeModel.ensureFileSelection()
        }
    }

    func activateEditorPane() {
        guard let pane = editorSession.paneID else { return }
        activePane = pane
        activeArea = .files
        isSearchFocused = false
        isTerminalInputFocused = false
    }

    func executeUserCommand(_ command: UserCommand, selection: [FileItem], in model: FileBrowserModel) {
        let started = UserCommandRunner.execute(
            command,
            selection: selection,
            currentDirectory: model.currentDirectory,
            terminalModel: command.terminal ? terminalModel : nil,
            onError: { error in
                model.show(error)
            }
        )
        if started && command.terminal {
            terminalModel.showOutput()
            isTerminalPaneVisible = true
        }
    }

    func onTerminalPaneVisibilityChange(isVisible: Bool) {
        if isVisible {
            // `followDirectory` early-returns once a session
            // exists, so re-opening the pane onto a still-alive
            // shell does not yank its CWD around — the shell
            // keeps wherever the user left it. The cwd sync
            // therefore only applies the very first time the
            // pane comes up after `exit` / app launch.
            terminalModel.followDirectory(activeModel.currentDirectory)
            if terminalModel.activeTab == .shell {
                // `open()` → `startSessionIfNeeded()` is a
                // no-op when the PTY is already running, so this
                // just refreshes the shell tab without spawning
                // a new session.
                terminalModel.open()
                activateTerminalPane()
            }
        } else {
            // Mirrors `setTerminalPaneVisible(false)`: hiding
            // the pane keeps the shell session alive in the
            // background.
            deactivateTerminalPaneIfNeeded()
        }
    }

    func activateTerminalPane() {
        terminalModel.open()
        activeArea = .terminal
        DispatchQueue.main.async {
            isTerminalInputFocused = true
        }
    }

    func deactivateTerminalPaneIfNeeded() {
        isTerminalInputFocused = false
        if activeArea == .terminal {
            focusFilePane()
        }
    }

    func refocusTerminalInputAfterCommandIfNeeded(isRunning: Bool) {
        guard !isRunning, isTerminalPaneVisible, activeArea == .terminal else { return }
        DispatchQueue.main.async {
            isTerminalInputFocused = true
        }
    }

    func closeTerminalPaneFromExitCommand() {
        setTerminalPaneVisible(false, focus: false)
    }

    /// Side-effect handler for `isFolderTreeVisible` changes.
    /// `MainPaneSplitView.Coordinator` owns the window
    /// `contentMinSize` and pane reallocation; this handler only
    /// owns the focus fallback (arrow keys / Return must not route
    /// to an invisible pane).
    func onFolderTreeVisibilityChange(from oldValue: Bool, to newValue: Bool) {
        guard oldValue != newValue else { return }
        if !newValue, activeArea == .folderTree {
            focusFilePane()
        }
    }

    /// Side-effect handler for `isPreviewVisible` changes.
    /// `MainPaneSplitView.Coordinator` owns the window
    /// `contentMinSize` and pane reallocation; this handler has
    /// nothing else to do.
    func onPreviewVisibilityChange(from oldValue: Bool, to newValue: Bool) {
        _ = (oldValue, newValue)
    }

    /// Swap the left and right pane directories. No-op when split is off or
    /// both panes are already on the same directory. Navigation records
    /// history on both sides so `Cmd+[` rolls back the swap.
    func swapPanes() {
        guard isSplitViewVisible else { return }
        let left = activePane.isRightColumn ? activePane.oppositeColumn : activePane
        modelForPane(left).swapDirectories(with: modelForPane(left.oppositeColumn))
    }
}

extension Notification.Name {
    static let terminalFileManagerSetSplitVisibility = Notification.Name("TerminalFileManager.setSplitVisibility")
    static let terminalFileManagerSetHorizontalSplitVisibility = Notification.Name("TerminalFileManager.setHorizontalSplitVisibility")
    /// Posted by `ViewMenuCommands` to request a left ⇄ right pane swap.
    /// Observed by `TerminalFileManagerView`.
    static let terminalFileManagerSwapPanes = Notification.Name("TerminalFileManager.swapPanes")
    static let terminalFileManagerNewTab = Notification.Name("TerminalFileManager.newTab")
    static let terminalFileManagerCloseTab = Notification.Name("TerminalFileManager.closeTab")
    static let terminalFileManagerPreviousTab = Notification.Name("TerminalFileManager.previousTab")
    static let terminalFileManagerNextTab = Notification.Name("TerminalFileManager.nextTab")
    static let terminalFileManagerToggleTerminalPane = Notification.Name("TerminalFileManager.toggleTerminalPane")
    static let terminalFileManagerFocusTerminalPane = Notification.Name("TerminalFileManager.focusTerminalPane")
    static let terminalFileManagerFocusFilePane = Notification.Name("TerminalFileManager.focusFilePane")
}
#endif
