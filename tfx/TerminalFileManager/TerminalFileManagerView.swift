#if os(macOS)
import AppKit
import Foundation
import SwiftUI

private enum DebugPaneToggleObserver {
    static var installed = false
}

struct TerminalFileManagerView: View {
    @StateObject var leftModel: FileBrowserModel
    @StateObject var rightModel: FileBrowserModel
    @StateObject var bottomLeftModel: FileBrowserModel
    @StateObject var bottomRightModel: FileBrowserModel
    @StateObject var terminalModel: BuiltInTerminalModel
    @PortableStorage("TerminalFileManager.isPreviewVisible") var isPreviewVisible = true
    @PortableStorage("TerminalFileManager.isSplitViewVisible") var isSplitViewVisible = false
    @PortableStorage("TerminalFileManager.isHorizontalSplitVisible") var isHorizontalSplitVisible = false
    @PortableStorage("TerminalFileManager.isFolderTreeVisible") var isFolderTreeVisible = true
    @PortableStorage("TerminalFileManager.isTerminalPaneVisible") var isTerminalPaneVisible = false
    @PortableStorage("TerminalFileManager.terminalPaneHeight") var terminalPaneHeight = TerminalFileManagerLayout.defaultTerminalPaneHeight
    @PortableStorage("TerminalFileManager.activePane") var activePaneRawValue = BrowserPaneID.left.rawValue
    @PortableStorage("TerminalFileManager.activeArea") var activeAreaRawValue = ActiveArea.files.rawValue
    @PortableStorage("TerminalFileManager.folderTreeWidth") var folderTreeWidth = TerminalFileManagerLayout.defaultFolderTreeWidth
    @PortableStorage("TerminalFileManager.previewWidth") var previewWidth = TerminalFileManagerLayout.defaultPreviewPaneWidth
    @PortableStorage("TerminalFileManager.fileNameColumnWidth") var fileNameColumnWidth = TerminalFileManagerLayout.defaultFileNameColumnWidth
    @PortableStorage("TerminalFileManager.fileColumnWidths") var fileColumnWidthsRaw = ""
    @PortableStorage("TerminalFileManager.fileColumnConfiguration") var fileColumnConfigurationRaw = FileListColumnConfiguration.defaultRawValue
    @StateObject private var openDirectoryRouter = AppOpenDirectoryRouter.shared
    @State var leftTabs: [FilePaneTab]
    @State var rightTabs: [FilePaneTab]
    @State var bottomLeftTabs: [FilePaneTab]
    @State var bottomRightTabs: [FilePaneTab]
    @State var leftActiveTabID: FilePaneTab.ID
    @State var rightActiveTabID: FilePaneTab.ID
    @State var bottomLeftActiveTabID: FilePaneTab.ID
    @State var bottomRightActiveTabID: FilePaneTab.ID
    @State private var terminalDragStartHeight: Double?
    @State private var terminalDisplayHeight: Double?
    @State var rightFileColumnWidths = FileListColumnWidths()
    @State var fileSplitRatio: CGFloat = 0.5
    @State var fileSplitDragStart: FileSplitDragStart?
    @State var isFileListSettingsPresented = false
    @State var isEditorSettingsPresented = false
    @State var isQuickPreviewPresented = false
    @StateObject var editorSession = VimEditorSession()
    @State var vimPending = ""
    @State var vimPendingTime: Date?
    @State var vimEnabled = VimConfiguration.loadEnabled()
    @State var hoverHelpText = ""
    @State private var hasAppliedStartupFocus = false
    @FocusState var isSearchFocused: Bool
    @FocusState var isTerminalInputFocused: Bool
    @Environment(\.design) var design
    @Environment(\.theme) var theme
    @EnvironmentObject var shortcutStore: ShortcutStore
    @EnvironmentObject var userCommandStore: UserCommandStore

    init(launchArguments: AppLaunchArguments.Parsed = AppLaunchArguments.parse()) {
        let defaults = PortablePreferences.shared
        var launchConfiguration = (try? AppLaunchConfigurationLoader.load()) ?? .default
        if let startupLayout = launchArguments.startupLayout {
            launchConfiguration.startupLayout = startupLayout
        }
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        let leftURL = launchArguments.initialDirectory ?? Self.restoredDirectory(forKey: "TerminalFileManager.leftDirectory", fallback: homeURL)
        let restoredRightURL = Self.restoredDirectory(forKey: "TerminalFileManager.rightDirectory", fallback: leftURL)
        let configuredSplitRightTabs = Self.startupTabs(
            launchConfiguration.startupRightFolderURLs
        )
        let restoredLeftTabs = Self.restoredTabs(
            forKey: "TerminalFileManager.leftTabs",
            fallback: leftURL
        )
        let restoredRightTabs = Self.restoredTabs(
            forKey: "TerminalFileManager.rightTabs",
            fallback: restoredRightURL
        )
        let leftTab = FilePaneTab(directory: leftURL)
        let initialLeftTabs: [FilePaneTab]
        let initialRightTabs: [FilePaneTab]
        let initialLeftActiveTabID: FilePaneTab.ID
        let initialRightActiveTabID: FilePaneTab.ID
        let initialLeftDirectory: URL
        let initialRightDirectory: URL
        let initialSplitViewVisible: Bool

        switch launchConfiguration.startupLayout {
        case .single:
            initialLeftTabs = [leftTab]
            initialRightTabs = [FilePaneTab(directory: leftURL)]
            initialLeftActiveTabID = leftTab.id
            initialRightActiveTabID = initialRightTabs[0].id
            initialLeftDirectory = leftURL
            initialRightDirectory = leftURL
            initialSplitViewVisible = false
        case .split:
            let splitRightTabs: [FilePaneTab]
            let splitRightActiveTabID: FilePaneTab.ID
            let splitRightDirectory: URL
            if let configuredSplitRightTabs {
                splitRightTabs = configuredSplitRightTabs.tabs
                splitRightActiveTabID = configuredSplitRightTabs.activeTabID
                splitRightDirectory = configuredSplitRightTabs.activeDirectory
            } else {
                splitRightTabs = restoredRightTabs.tabs
                splitRightActiveTabID = restoredRightTabs.activeTabID
                splitRightDirectory = restoredRightTabs.activeDirectory
            }
            initialLeftTabs = [leftTab]
            initialRightTabs = splitRightTabs
            initialLeftActiveTabID = leftTab.id
            initialRightActiveTabID = splitRightActiveTabID
            initialLeftDirectory = leftURL
            initialRightDirectory = splitRightDirectory
            initialSplitViewVisible = true
        case .restore:
            initialLeftTabs = restoredLeftTabs.tabs
            initialRightTabs = restoredRightTabs.tabs
            initialLeftActiveTabID = restoredLeftTabs.activeTabID
            initialRightActiveTabID = restoredRightTabs.activeTabID
            initialLeftDirectory = restoredLeftTabs.activeDirectory
            initialRightDirectory = restoredRightTabs.activeDirectory
            initialSplitViewVisible = defaults.bool(forKey: "TerminalFileManager.isSplitViewVisible")
        }

        let restoresLayout = launchConfiguration.startupLayout == .restore
        let initialHorizontalSplitVisible = restoresLayout
            && defaults.bool(forKey: "TerminalFileManager.isHorizontalSplitVisible")
        let initialActivePane = restoresLayout
            ? defaults.string(forKey: "TerminalFileManager.activePane").flatMap(BrowserPaneID.init(rawValue:)) ?? .left
            : .left
        let bottomLeftURL = Self.restoredDirectory(
            forKey: "TerminalFileManager.bottomLeftDirectory", fallback: initialLeftDirectory
        )
        let bottomRightURL = Self.restoredDirectory(
            forKey: "TerminalFileManager.bottomRightDirectory", fallback: initialRightDirectory
        )
        let initialBottomLeftTabs = Self.restoredTabs(
            forKey: "TerminalFileManager.bottomLeftTabs", fallback: bottomLeftURL
        )
        let initialBottomRightTabs = Self.restoredTabs(
            forKey: "TerminalFileManager.bottomRightTabs", fallback: bottomRightURL
        )
        let bottomLeft = restoresLayout ? initialBottomLeftTabs : RestoredFilePaneTabs(
            tabs: [FilePaneTab(directory: initialLeftDirectory)], activeIndex: 0
        )
        let bottomRight = restoresLayout ? initialBottomRightTabs : RestoredFilePaneTabs(
            tabs: [FilePaneTab(directory: initialRightDirectory)], activeIndex: 0
        )

        _leftModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: initialLeftDirectory))
        _rightModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: initialRightDirectory))
        _bottomLeftModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: bottomLeft.activeDirectory))
        _bottomRightModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: bottomRight.activeDirectory))
        _terminalModel = StateObject(wrappedValue: BuiltInTerminalModel(currentDirectory: initialLeftDirectory))
        _leftTabs = State(initialValue: initialLeftTabs)
        _rightTabs = State(initialValue: initialRightTabs)
        _bottomLeftTabs = State(initialValue: bottomLeft.tabs)
        _bottomRightTabs = State(initialValue: bottomRight.tabs)
        _leftActiveTabID = State(initialValue: initialLeftActiveTabID)
        _rightActiveTabID = State(initialValue: initialRightActiveTabID)
        _bottomLeftActiveTabID = State(initialValue: bottomLeft.activeTabID)
        _bottomRightActiveTabID = State(initialValue: bottomRight.activeTabID)

        // Startup-only settings: applied EXACTLY ONCE per process,
        // not on every re-init of the SwiftUI struct. SwiftUI
        // re-creates `TerminalFileManagerView` whenever a parent
        // re-renders (e.g. after `didBecomeActive` reloads any
        // EnvironmentObject store), so unguarded writes here used
        // to clobber the user's in-session pane toggles every
        // time they switched away from and back to the app.
        // Precedence: command-line flag > config.toml >
        // previously saved @PortableStorage value (unchanged).
        Self.applyStartupOverridesIfNeeded(
            defaults: defaults,
            initialSplitViewVisible: initialSplitViewVisible,
            initialHorizontalSplitVisible: initialHorizontalSplitVisible,
            initialActivePane: initialActivePane,
            launchArguments: launchArguments,
            launchConfiguration: launchConfiguration
        )
    }

    private static var hasAppliedStartupOverrides = false
    private static func applyStartupOverridesIfNeeded(
        defaults: PortablePreferences,
        initialSplitViewVisible: Bool,
        initialHorizontalSplitVisible: Bool,
        initialActivePane: BrowserPaneID,
        launchArguments: AppLaunchArguments.Parsed,
        launchConfiguration: AppLaunchConfiguration
    ) {
        guard !hasAppliedStartupOverrides else { return }
        hasAppliedStartupOverrides = true

        defaults.set(initialSplitViewVisible, forKey: "TerminalFileManager.isSplitViewVisible")
        defaults.set(initialHorizontalSplitVisible, forKey: "TerminalFileManager.isHorizontalSplitVisible")
        if let previewVisible = launchArguments.previewVisible ?? launchConfiguration.startupPreviewVisible {
            defaults.set(previewVisible, forKey: "TerminalFileManager.isPreviewVisible")
        }
        if let terminalVisible = launchArguments.terminalVisible ?? launchConfiguration.startupTerminalVisible {
            defaults.set(terminalVisible, forKey: "TerminalFileManager.isTerminalPaneVisible")
        }
        if let folderTreeVisible = launchConfiguration.startupFolderTreeVisible {
            defaults.set(folderTreeVisible, forKey: "TerminalFileManager.isFolderTreeVisible")
        }
        defaults.set(initialActivePane.rawValue, forKey: "TerminalFileManager.activePane")
        defaults.set(ActiveArea.files.rawValue, forKey: "TerminalFileManager.activeArea")
    }

    var body: some View {
        errorAlertView
    }

    private var baseView: AnyView {
        AnyView(AnyView(rootLayout)
            .background(WindowFrameAutosaver(
                name: "TerminalFileManagerWindow",
                allowsTransparency: design.opacity.background < 1
            ))
            // `NSWindow.contentMinSize` is owned by
            // `MainPaneSplitView.Coordinator`. Pane toggles reallocate
            // the existing window content instead of resizing the
            // window directly, so this view must not add a second
            // content-minimum writer.
            .background(KeyboardEventHandler(isEnabled: keyboardHandlerEnabled) { event in
                handleKeyEvent(event)
            })
            .onReceive(NotificationCenter.default.publisher(for: VimConfiguration.reloadNotification)) { _ in
                vimEnabled = VimConfiguration.loadEnabled()
                vimPending = ""
            }
            .background(EditorWindowGuard(session: editorSession))
            .background(Color.clear)
        )
    }

    /// True when the global keyboard handler should be the
    /// window's first responder. Disabled while:
    ///   - the search field is focused (it owns the keys);
    ///   - the terminal area is active (xterm owns the keys);
    ///   - an inline file-name edit is in progress (the
    ///     row's TextField must keep first responder; without
    ///     this guard `KeyHandlingNSView.updateNSView`
    ///     re-races for first responder on every re-render
    ///     triggered by the post-create file-list refresh and
    ///     steals focus from the rename TextField, which
    ///     manifests as an AttributeGraph cycle plus the new-
    ///     folder name field appearing to auto-commit before
    ///     the user can type a single character).
    private var keyboardHandlerEnabled: Bool {
        guard editorSession.document == nil else { return false }
        guard !isSearchFocused else { return false }
        guard activeArea != .terminal else { return false }
        if visiblePaneIDs.contains(where: { modelForPane($0).inlineNameEdit != nil }) { return false }
        return true
    }

    private var lifecycleView: AnyView {
        AnyView(baseView
            .onAppear(perform: handleAppear)
            .onChange(of: openDirectoryRouter.request) {
                openRequestedDirectoryIfNeeded()
            }
            .onChange(of: leftModel.currentDirectory) {
                onPaneDirectoryChange(.left)
            }
            .onChange(of: rightModel.currentDirectory) {
                onPaneDirectoryChange(.right)
            }
            .onChange(of: bottomLeftModel.currentDirectory) { onPaneDirectoryChange(.bottomLeft) }
            .onChange(of: bottomRightModel.currentDirectory) { onPaneDirectoryChange(.bottomRight) }
            .onChange(of: isTerminalPaneVisible) { _, isVisible in
                terminalDragStartHeight = nil
                terminalDisplayHeight = nil
                onTerminalPaneVisibilityChange(isVisible: isVisible)
            }
            .onChange(of: terminalModel.isRunning) { _, isRunning in
                refocusTerminalInputAfterCommandIfNeeded(isRunning: isRunning)
            }
            .onChange(of: terminalModel.terminalExitRequestID) {
                closeTerminalPaneFromExitCommand()
            }
            .onChange(of: activeArea) { _, newValue in
                if newValue != .terminal {
                    isTerminalInputFocused = false
                }
            }
            .onChange(of: isPreviewVisible) { oldValue, newValue in
                onPreviewVisibilityChange(from: oldValue, to: newValue)
            }
            .onChange(of: isFolderTreeVisible) { oldValue, newValue in
                onFolderTreeVisibilityChange(from: oldValue, to: newValue)
            }
        )
    }

    private var notificationView: AnyView {
        AnyView(lifecycleView
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerSetSplitVisibility)) { notification in
                if let visible = notification.object as? Bool {
                    setSplitViewVisible(visible)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerSetHorizontalSplitVisibility)) { notification in
                if let visible = notification.object as? Bool { setHorizontalSplitVisible(visible) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerSwapPanes)) { _ in
                swapPanes()
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerNewTab)) { _ in
                openNewTab()
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerCloseTab)) { _ in
                closeActiveTab()
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerPreviousTab)) { _ in
                selectAdjacentTab(delta: -1)
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerNextTab)) { _ in
                selectAdjacentTab(delta: 1)
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerToggleTerminalPane)) { _ in
                toggleTerminalPane()
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerFocusTerminalPane)) { _ in
                focusTerminalPane()
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalFileManagerFocusFilePane)) { _ in
                focusFilePane()
            }
        )
    }

    private var errorAlertView: AnyView {
        AnyView(notificationView
            .alert(activeErrorTitle, isPresented: Binding(
                get: { errorModel != nil },
                set: { isPresented in
                    if !isPresented {
                        BrowserPaneID.allCases.forEach { modelForPane($0).dismissError() }
                    }
                }
            )) {
                Button(activeErrorButtonTitle, role: .cancel) {
                    BrowserPaneID.allCases.forEach { modelForPane($0).dismissError() }
                }
            } message: {
                Text(activeErrorMessage)
            }
        )
    }

    private var rootLayout: some View {
        VStack(spacing: 0) {
            header

            GeometryReader { geometry in
                mainLayout(in: geometry)
            }

            FileOperationStatusBar()
        }
        .overlay {
            if isQuickPreviewPresented {
                QuickPreviewOverlay(items: activeModel.selectedItems) {
                    isQuickPreviewPresented = false
                }
                .zIndex(10)
            }
        }
    }

    private var errorModel: FileBrowserModel? {
        BrowserPaneID.allCases.map { modelForPane($0) }.first(where: \.isShowingError)
    }

    private var activeErrorTitle: String {
        errorModel?.errorTitle ?? activeModel.errorTitle
    }

    private var activeErrorButtonTitle: String {
        errorModel?.errorButtonTitle ?? activeModel.errorButtonTitle
    }

    private var activeErrorMessage: String {
        errorModel?.errorMessage ?? activeModel.errorMessage
    }

    private func mainLayout(in geometry: GeometryProxy) -> some View {
        // The AppKit container owns horizontal allocation. Resolve the vertical split here.
        let totalWidth = geometry.size.width
        let dividerHeight = isTerminalPaneVisible ? TerminalFileManagerLayout.dividerWidth : 0
        let verticalLayout = PaneLayoutResolver.verticalPanes(
            totalHeight: geometry.size.height,
            dividerHeight: dividerHeight,
            isTerminalVisible: isTerminalPaneVisible,
            displayedTerminalHeight: terminalDisplayHeight ?? terminalPaneHeight,
            minimumMainHeight: TerminalFileManagerLayout.minimumFileAreaHeight(isHorizontalSplitVisible: isHorizontalSplitVisible)
        )
        let terminalHeight = verticalLayout.terminalHeight
        let mainHeight = verticalLayout.mainHeight

        return VStack(spacing: 0) {
            mainPaneSplit
                .frame(width: totalWidth, height: mainHeight)
                .clipped()

            if isTerminalPaneVisible {
                terminalArea(totalHeight: geometry.size.height, terminalHeight: terminalHeight)
                    .frame(width: totalWidth, height: terminalHeight + dividerHeight)
                    .clipped()
            }
        }
        .frame(width: totalWidth, height: geometry.size.height, alignment: .top)
        .clipped()
        .onChange(of: geometry.size.height) { oldHeight, newHeight in
            updateTerminalDisplayHeight(from: oldHeight, to: newHeight)
        }
    }

    /// The AppKit container positions all three panes and both dividers together.
    private var mainPaneSplit: some View {
        MainPaneSplitView(
            folderContent: AnyView(
                FolderTreePane(
                    model: activeModel,
                    isActive: activeArea == .folderTree,
                    activate: { activeArea = .folderTree }
                )
            ),
            fileAreaContent: AnyView(fileArea),
            previewContent: AnyView(previewPane),
            isFolderVisible: isFolderTreeVisible,
            isPreviewVisible: isPreviewVisible,
            folderWidth: Binding(
                get: { folderTreeWidth },
                set: { setStoredWidth(.folderTree, $0) }
            ),
            previewWidth: Binding(
                get: { previewWidth },
                set: { setStoredWidth(.preview, $0) }
            ),
            isSplitViewVisible: isSplitViewVisible,
            fileAreaMinimumWidth: TerminalFileManagerLayout.minimumFileAreaWidth(
                isSplitViewVisible: isSplitViewVisible
            ),
            minimumWindowHeight: TerminalFileManagerLayout.minimumWindowHeight(
                isTerminalPaneVisible: isTerminalPaneVisible,
                isHorizontalSplitVisible: isHorizontalSplitVisible
            )
        )
    }

    @ViewBuilder
    private var previewPane: some View {
        if activeArea == .folderTree, isFolderTreeVisible,
           !(activeModel.isBrowsingArchive && activeModel.selectedFolderTreeURL == activeModel.currentDirectory) {
            let folderURL = activeModel.selectedFolderTreeURL
            PreviewPane(urls: [folderURL], directoryURLs: [folderURL.standardizedFileURL])
        } else {
            PreviewPane(
                urls: activeModel.previewURLs,
                directoryURLs: activeModel.previewDirectoryURLs
            )
        }
    }

    private func terminalArea(totalHeight: CGFloat, terminalHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            HorizontalSplitDragHandle {
                terminalDragStartHeight = Double(terminalHeight)
            } onChanged: { translation in
                guard let baseHeight = terminalDragStartHeight else { return }
                terminalDisplayHeight = resolvedTerminalHeight(
                    totalHeight: totalHeight,
                    proposedHeight: baseHeight - translation
                )
            } onEnded: { translation in
                guard let baseHeight = terminalDragStartHeight else { return }
                let resolvedHeight = resolvedTerminalHeight(
                    totalHeight: totalHeight,
                    proposedHeight: baseHeight - translation
                )
                terminalDisplayHeight = resolvedHeight
                terminalPaneHeight = resolvedHeight
                terminalDragStartHeight = nil
            }

            BuiltInTerminalPane(
                model: terminalModel,
                isActive: activeArea == .terminal,
                isInputFocused: $isTerminalInputFocused,
                activate: focusTerminalPane,
                syncFilePaneToTerminal: { url in
                    activeModel.navigate(to: url)
                }
            )
            .frame(height: terminalHeight)
        }
    }

    private func resolvedTerminalHeight(totalHeight: CGFloat, proposedHeight: Double) -> Double {
        let layout = PaneLayoutResolver.verticalPanes(
            totalHeight: totalHeight,
            dividerHeight: TerminalFileManagerLayout.dividerWidth,
            isTerminalVisible: true,
            displayedTerminalHeight: proposedHeight,
            minimumMainHeight: TerminalFileManagerLayout.minimumFileAreaHeight(isHorizontalSplitVisible: isHorizontalSplitVisible)
        )
        return Double(layout.terminalHeight)
    }

    private func updateTerminalDisplayHeight(from oldTotalHeight: CGFloat, to newTotalHeight: CGFloat) {
        guard isTerminalPaneVisible else {
            terminalDisplayHeight = nil
            return
        }
        guard oldTotalHeight > 0, newTotalHeight > 0 else { return }

        let dividerHeight = TerminalFileManagerLayout.dividerWidth
        let oldLayout = PaneLayoutResolver.verticalPanes(
            totalHeight: oldTotalHeight,
            dividerHeight: dividerHeight,
            isTerminalVisible: true,
            displayedTerminalHeight: terminalDisplayHeight ?? terminalPaneHeight,
            minimumMainHeight: TerminalFileManagerLayout.minimumFileAreaHeight(isHorizontalSplitVisible: isHorizontalSplitVisible)
        )
        let proposedTerminalHeight = Double(
            oldLayout.terminalHeight + (newTotalHeight - oldTotalHeight)
        )
        let newLayout = PaneLayoutResolver.verticalPanes(
            totalHeight: newTotalHeight,
            dividerHeight: dividerHeight,
            isTerminalVisible: true,
            displayedTerminalHeight: proposedTerminalHeight,
            minimumMainHeight: TerminalFileManagerLayout.minimumFileAreaHeight(isHorizontalSplitVisible: isHorizontalSplitVisible)
        )
        terminalDisplayHeight = Double(newLayout.terminalHeight)
    }

    private func onPaneDirectoryChange(_ paneID: BrowserPaneID) {
        guard !tabs(for: paneID).isEmpty else { return }
        let paneModel = modelForPane(paneID)
        PortablePreferences.shared.set(paneModel.currentDirectory.path, forKey: directoryStorageKey(for: paneID))
        updateActiveTabDirectory(paneModel.currentDirectory, for: paneID)
        if paneID == activePane { isSearchFocused = false }
    }

    private func handleAppear() {
        openRequestedDirectoryIfNeeded()
        applyStartupFocusIfNeeded()
        installDebugPaneToggleObserverIfNeeded()
        installTerminalCommandHandlerIfNeeded()
        // `NSWindow.contentMinSize` is set by
        // `MainPaneSplitView.Coordinator.applyContentMinSize` on
        // the first `updateNSView`, which fires right after
        // `makeNSView` schedules its initial async pass — no
        // additional appear-time setup needed here.
    }

    /// An executable drop prepares a command in the window's own
    /// terminal. Its foreground process may be handling arbitrary input,
    /// so the user explicitly pastes and executes the copied command.
    private func installTerminalCommandHandlerIfNeeded() {
        let handler: ([URL]) -> Void = { urls in
            setTerminalPaneVisible(true, focus: true)
            terminalModel.copyDroppedCommand(urls)
        }
        for pane in BrowserPaneID.allCases {
            let model = modelForPane(pane)
            if model.prepareTerminalCommandHandler == nil {
                model.prepareTerminalCommandHandler = handler
            }
        }
    }

    /// Listens (when `TFX_PANE_LAYOUT_LOGS=1`) for distributed
    /// notifications driving pane visibility from the probe shell
    /// script. Lets the probe trigger in-process toggles of preview/
    /// folder without needing Accessibility permission for osascript
    /// keystroke injection.
    private func installDebugPaneToggleObserverIfNeeded() {
        guard ProcessInfo.processInfo.environment["TFX_PANE_LAYOUT_LOGS"] == "1" else { return }
        guard !DebugPaneToggleObserver.installed else { return }
        DebugPaneToggleObserver.installed = true
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            forName: Notification.Name("org.spumoni.tfx.debug.togglePreview"),
            object: nil,
            queue: .main
        ) { _ in
            let key = "TerminalFileManager.isPreviewVisible"
            let current = PortablePreferences.shared.object(forKey: key) as? Bool ?? true
            PortablePreferences.shared.set(!current, forKey: key)
        }
        center.addObserver(
            forName: Notification.Name("org.spumoni.tfx.debug.toggleFolder"),
            object: nil,
            queue: .main
        ) { _ in
            let key = "TerminalFileManager.isFolderTreeVisible"
            let current = PortablePreferences.shared.object(forKey: key) as? Bool ?? true
            PortablePreferences.shared.set(!current, forKey: key)
        }
    }

    /// Set the initial keyboard focus to the left file pane with the `..`
    /// row pre-selected (when navigation up is possible). Runs once on the
    /// first appear so subsequent re-entries — including window restoration
    /// — do not clobber the user's selection.
    private func applyStartupFocusIfNeeded() {
        guard !hasAppliedStartupFocus else { return }
        hasAppliedStartupFocus = true

        // Pending an open-from-Finder request always wins; that path sets
        // its own focus through `openRequestedDirectoryIfNeeded`.
        guard openDirectoryRouter.request == nil else { return }

        activePane = visiblePaneIDs[0]
        if activeModel.canGoUp {
            activeModel.isParentDirectorySelected = true
        }
        // Use `focusFilePane()` so the keyboard focus actually
        // lands on the file pane's key-handler view at startup.
        // Just setting `activeArea = .files` isn't enough: the
        // search field's hosted `NSTextView` may already be
        // first responder (SwiftUI default), which
        // `KeyHandlingNSView` won't pre-empt unless we
        // explicitly clear `isSearchFocused` /
        // `isTerminalInputFocused`. Without this, arrow keys
        // don't work until the user clicks into the file list.
        focusFilePane()
    }

    private func openRequestedDirectoryIfNeeded() {
        guard let directory = openDirectoryRouter.request?.directory else {
            return
        }

        activePane = visiblePaneIDs[0]
        activeArea = .files
        activeModel.navigate(to: directory, opensParentForFiles: true)
        NSApp.activate()
    }
}

/// Window-wide operation feedback stays below the terminal and never covers file rows.
private struct FileOperationStatusBar: View {
    @ObservedObject private var registry = FileOperationRegistry.shared
    @State private var isDetailsPresented = false
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme

    private var activeOperations: [FileOperationProgressViewModel] {
        registry.visibleOperations.filter { !$0.state.isFinished }
            .sorted { $0.startedAt < $1.startedAt }
    }

    private var latestResult: FileOperationProgressViewModel? {
        registry.visibleOperations.filter { $0.state.isFinished }
            .max { ($0.finishedAt ?? $0.startedAt) < ($1.finishedAt ?? $1.startedAt) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if let operation = activeOperations.first ?? latestResult {
                Button {
                    isDetailsPresented.toggle()
                } label: {
                    FileOperationStatusSummary(operation: operation)
                }
                .buttonStyle(.plain)
                .help("Show file operation details")
                .popover(isPresented: $isDetailsPresented, arrowEdge: .top) {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(activeOperations) { operation in
                                FileOperationProgressCard(operation: operation)
                            }
                            if let latestResult {
                                FileOperationProgressCard(operation: latestResult)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 480, height: 240)
                }
            }
        }
        .font(design.fonts.swiftUIFont(for: .statusLine))
        .foregroundStyle(theme.statusLineForegroundActive)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(theme.statusLineBackground.opacity(design.opacity.background))
        .overlay(alignment: .top) {
            Rectangle().fill(theme.paneBorderInactive).frame(height: 1)
        }
    }
}

private struct FileOperationStatusSummary: View {
    @ObservedObject var operation: FileOperationProgressViewModel

    var body: some View {
        HStack(spacing: 6) {
            Text(operation.kind.title)
            Text(operation.cancellationRequested && !operation.state.isFinished
                 ? String(localized: "Cancelling…") : operation.state.title)
            if !operation.state.isFinished {
                Text(max(0, min(1, operation.fractionCompleted)), format: .percent.precision(.fractionLength(0)))
            }
            if !operation.currentFileName.isEmpty {
                Text(operation.currentFileName)
                    .truncationMode(.middle)
            }
        }
        .lineLimit(1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

#endif
