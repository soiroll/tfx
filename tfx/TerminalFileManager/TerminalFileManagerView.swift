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
    @StateObject var terminalModel: BuiltInTerminalModel
    @PortableStorage("TerminalFileManager.isPreviewVisible") var isPreviewVisible = true
    @PortableStorage("TerminalFileManager.isSplitViewVisible") var isSplitViewVisible = false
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
    @State var leftActiveTabID: FilePaneTab.ID
    @State var rightActiveTabID: FilePaneTab.ID
    @State private var folderDragStartWidth: Double?
    @State private var previewDragStartWidth: Double?
    @State private var terminalDragStartHeight: Double?
    @State private var terminalDisplayHeight: Double?
    @State var rightFileColumnWidths = FileListColumnWidths()
    @State var fileSplitRatio: CGFloat = 0.5
    @State var fileSplitDragStart: FileSplitDragStart?
    @State var isFileListSettingsPresented = false
    @State var isEditorSettingsPresented = false
    @State var isQuickPreviewPresented = false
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

        _leftModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: initialLeftDirectory))
        _rightModel = StateObject(wrappedValue: FileBrowserModel(initialDirectory: initialRightDirectory))
        _terminalModel = StateObject(wrappedValue: BuiltInTerminalModel(currentDirectory: initialLeftDirectory))
        _leftTabs = State(initialValue: initialLeftTabs)
        _rightTabs = State(initialValue: initialRightTabs)
        _leftActiveTabID = State(initialValue: initialLeftActiveTabID)
        _rightActiveTabID = State(initialValue: initialRightActiveTabID)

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
            launchArguments: launchArguments,
            launchConfiguration: launchConfiguration
        )
    }

    private static var hasAppliedStartupOverrides = false
    private static func applyStartupOverridesIfNeeded(
        defaults: PortablePreferences,
        initialSplitViewVisible: Bool,
        launchArguments: AppLaunchArguments.Parsed,
        launchConfiguration: AppLaunchConfiguration
    ) {
        guard !hasAppliedStartupOverrides else { return }
        hasAppliedStartupOverrides = true

        defaults.set(initialSplitViewVisible, forKey: "TerminalFileManager.isSplitViewVisible")
        if let previewVisible = launchArguments.previewVisible ?? launchConfiguration.startupPreviewVisible {
            defaults.set(previewVisible, forKey: "TerminalFileManager.isPreviewVisible")
        }
        if let terminalVisible = launchArguments.terminalVisible ?? launchConfiguration.startupTerminalVisible {
            defaults.set(terminalVisible, forKey: "TerminalFileManager.isTerminalPaneVisible")
        }
        if let folderTreeVisible = launchConfiguration.startupFolderTreeVisible {
            defaults.set(folderTreeVisible, forKey: "TerminalFileManager.isFolderTreeVisible")
        }
        defaults.set(BrowserPaneID.left.rawValue, forKey: "TerminalFileManager.activePane")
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
        guard !isSearchFocused else { return false }
        guard activeArea != .terminal else { return false }
        if leftModel.inlineNameEdit != nil || rightModel.inlineNameEdit != nil { return false }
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
            .onChange(of: isSplitViewVisible) { oldValue, newValue in
                onSplitViewVisibilityChange(from: oldValue, to: newValue)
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
                get: { leftModel.isShowingError || rightModel.isShowingError },
                set: { isPresented in
                    if !isPresented {
                        leftModel.dismissError()
                        rightModel.dismissError()
                    }
                }
            )) {
                Button(activeErrorButtonTitle, role: .cancel) {
                    leftModel.dismissError()
                    rightModel.dismissError()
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

    private var activeErrorTitle: String {
        leftModel.isShowingError ? leftModel.errorTitle : rightModel.errorTitle
    }

    private var activeErrorButtonTitle: String {
        leftModel.isShowingError ? leftModel.errorButtonTitle : rightModel.errorButtonTitle
    }

    private var activeErrorMessage: String {
        leftModel.isShowingError ? leftModel.errorMessage : rightModel.errorMessage
    }

    private func mainLayout(in geometry: GeometryProxy) -> some View {
        // CRITICAL invariant: `folderWidth + dividers + mainWidth +
        // previewPaneWidth` MUST equal `totalWidth`, which itself MUST
        // equal `geometry.size.width`. If the sum exceeds geometry,
        // the HStack overflows on both sides (center-aligned within
        // its parent) and adjacent panes draw on top of the file
        // pane's outer edges — visually erasing the active pane's
        // left and right borders. So:
        //   * `totalWidth` is taken straight from geometry. The
        //     per-configuration minimum is enforced upstream via
        //     `NSWindow.contentMinSize` (`applyWindowContentMinSize`),
        //     never by inflating the layout width here.
        //   * `mainWidth` has NO floor — the file area is the
        //     designated squeeze target if the window is briefly
        //     narrower than its content-min during a resize. Folder
        //     and preview keep their per-pane minimums (via their
        //     clamp helpers), the file area absorbs whatever is left
        //     (down to zero, clamped non-negative).
        // Snap pane widths to integer points so every pane boundary
        // lands on a whole pixel (sub-pixel divider positions blur
        // their 1pt strokes and accumulate visible rounding errors
        // across the layout). The file area absorbs whatever residue
        // remains so the `Σ = geometry.size.width` invariant still
        // holds exactly.
        let totalWidth = geometry.size.width
        let dividerHeight = isTerminalPaneVisible ? TerminalFileManagerLayout.dividerWidth : 0
        let verticalLayout = PaneLayoutResolver.verticalPanes(
            totalHeight: geometry.size.height,
            dividerHeight: dividerHeight,
            isTerminalVisible: isTerminalPaneVisible,
            displayedTerminalHeight: terminalDisplayHeight ?? terminalPaneHeight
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
                isTerminalPaneVisible: isTerminalPaneVisible
            )
        )
    }

    private func mainHorizontalLayout(
        totalWidth: CGFloat,
        folderWidth: CGFloat,
        mainWidth: CGFloat,
        mainHeight: CGFloat,
        previewPaneWidth: CGFloat
    ) -> some View {
        HStack(spacing: 0) {
            if isFolderTreeVisible {
                FolderTreePane(
                    model: activeModel,
                    isActive: activeArea == .folderTree,
                    activate: { activeArea = .folderTree }
                )
                .frame(width: folderWidth, height: mainHeight)

                SplitDragHandle {
                    folderDragStartWidth = folderTreeWidth
                } onChanged: { translation in
                    let baseWidth = folderDragStartWidth ?? folderTreeWidth
                    let reserved = TerminalFileManagerLayout.widthReservedRightOfFolderTree(
                        isSplitViewVisible: isSplitViewVisible,
                        isPreviewVisible: isPreviewVisible
                    )
                    setStoredWidth(.folderTree, clamp(
                        baseWidth + translation,
                        min: Double(TerminalFileManagerLayout.minimumFolderTreeWidth),
                        max: max(
                            Double(TerminalFileManagerLayout.minimumFolderTreeWidth),
                            Double(totalWidth - reserved)
                        )
                    ))
                } onEnded: {
                    folderDragStartWidth = nil
                }
            }

            fileArea
                .frame(width: mainWidth, height: mainHeight)
                .clipped()

            if isPreviewVisible {
                SplitDragHandle {
                    previewDragStartWidth = previewWidth
                } onChanged: { translation in
                    let baseWidth = previewDragStartWidth ?? previewWidth
                    let reserved = TerminalFileManagerLayout.widthReservedLeftOfPreview(
                        currentFolderWidth: folderWidth,
                        isFolderTreeVisible: isFolderTreeVisible,
                        isSplitViewVisible: isSplitViewVisible
                    )
                    setStoredWidth(.preview, clamp(
                        baseWidth - translation,
                        min: Double(TerminalFileManagerLayout.minimumPreviewPaneWidth),
                        max: max(
                            Double(TerminalFileManagerLayout.minimumPreviewPaneWidth),
                            Double(totalWidth - reserved)
                        )
                    ))
                } onEnded: {
                    previewDragStartWidth = nil
                }

                previewPane
                    .frame(width: previewPaneWidth, height: mainHeight)
                    .clipped()
            }
        }
        .frame(width: totalWidth, height: mainHeight)
        .clipped()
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
            displayedTerminalHeight: proposedHeight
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
            displayedTerminalHeight: terminalDisplayHeight ?? terminalPaneHeight
        )
        let proposedTerminalHeight = Double(
            oldLayout.terminalHeight + (newTotalHeight - oldTotalHeight)
        )
        let newLayout = PaneLayoutResolver.verticalPanes(
            totalHeight: newTotalHeight,
            dividerHeight: dividerHeight,
            isTerminalVisible: true,
            displayedTerminalHeight: proposedTerminalHeight
        )
        terminalDisplayHeight = Double(newLayout.terminalHeight)
    }

    private func onPaneDirectoryChange(_ paneID: BrowserPaneID) {
        let paneModel = modelForPane(paneID)
        PortablePreferences.shared.set(paneModel.currentDirectory.path, forKey: "TerminalFileManager.\(paneID.rawValue)Directory")
        updateActiveTabDirectory(paneModel.currentDirectory, for: paneID)
        isSearchFocused = false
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
        if leftModel.prepareTerminalCommandHandler == nil {
            leftModel.prepareTerminalCommandHandler = handler
        }
        if rightModel.prepareTerminalCommandHandler == nil {
            rightModel.prepareTerminalCommandHandler = handler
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

        activePane = .left
        if leftModel.canGoUp {
            leftModel.isParentDirectorySelected = true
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

        activePane = .left
        activeArea = .files
        leftModel.navigate(to: directory, opensParentForFiles: true)
        NSApp.activate()
    }

    func clampedFolderWidth(totalWidth: CGFloat) -> CGFloat {
        Self.clampedFolderWidth(
            totalWidth: totalWidth,
            storedFolderWidth: folderTreeWidth,
            isSplitViewVisible: isSplitViewVisible,
            isPreviewVisible: isPreviewVisible
        )
    }

    func clampedPreviewWidth(totalWidth: CGFloat, folderWidth: CGFloat) -> CGFloat {
        Self.clampedPreviewWidth(
            totalWidth: totalWidth,
            folderWidth: folderWidth,
            storedPreviewWidth: previewWidth,
            isFolderTreeVisible: isFolderTreeVisible,
            isSplitViewVisible: isSplitViewVisible
        )
    }

    private func clampedTerminalHeight(totalHeight: CGFloat) -> CGFloat {
        CGFloat(clamp(
            terminalPaneHeight,
            min: Double(TerminalFileManagerLayout.minimumTerminalPaneHeight),
            max: max(
                Double(TerminalFileManagerLayout.minimumTerminalPaneHeight),
                Double(totalHeight - TerminalFileManagerLayout.minimumMainAreaHeight)
            )
        ))
    }

    static func clampedFolderWidth(
        totalWidth: CGFloat,
        storedFolderWidth: Double,
        isSplitViewVisible: Bool,
        isPreviewVisible: Bool
    ) -> CGFloat {
        let reserved = TerminalFileManagerLayout.widthReservedRightOfFolderTree(
            isSplitViewVisible: isSplitViewVisible,
            isPreviewVisible: isPreviewVisible
        )
        return CGFloat(clampedDouble(
            storedFolderWidth,
            min: Double(TerminalFileManagerLayout.minimumFolderTreeWidth),
            max: max(
                Double(TerminalFileManagerLayout.minimumFolderTreeWidth),
                Double(totalWidth - reserved)
            )
        ))
    }

    static func clampedPreviewWidth(
        totalWidth: CGFloat,
        folderWidth: CGFloat,
        storedPreviewWidth: Double,
        isFolderTreeVisible: Bool,
        isSplitViewVisible: Bool
    ) -> CGFloat {
        let reserved = TerminalFileManagerLayout.widthReservedLeftOfPreview(
            currentFolderWidth: folderWidth,
            isFolderTreeVisible: isFolderTreeVisible,
            isSplitViewVisible: isSplitViewVisible
        )
        return CGFloat(clampedDouble(
            storedPreviewWidth,
            min: Double(TerminalFileManagerLayout.minimumPreviewPaneWidth),
            max: max(
                Double(TerminalFileManagerLayout.minimumPreviewPaneWidth),
                Double(totalWidth - reserved)
            )
        ))
    }

}

#endif
