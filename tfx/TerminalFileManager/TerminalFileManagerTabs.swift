#if os(macOS)
import Foundation
import SwiftUI

struct FilePaneTab: Identifiable, Equatable {
    let id: UUID
    var directory: URL

    init(id: UUID = UUID(), directory: URL) {
        self.id = id
        self.directory = directory.standardizedFileURL
    }

    static func adjacent(in tabs: [Self], activeID: ID, pendingID: ID?, delta: Int) -> Self? {
        guard tabs.count > 1 else { return nil }
        let index = tabs.firstIndex { $0.id == pendingID }
            ?? tabs.firstIndex { $0.id == activeID } ?? 0
        let offset = delta % tabs.count
        return tabs[(index + offset + tabs.count) % tabs.count]
    }
}

private struct PersistedFilePaneTabs: Codable {
    var paths: [String]
    var activeIndex: Int
}

struct RestoredFilePaneTabs {
    var tabs: [FilePaneTab]
    var activeIndex: Int

    var activeTabID: FilePaneTab.ID {
        tabs[activeIndex].id
    }

    var activeDirectory: URL {
        tabs[activeIndex].directory
    }
}

extension TerminalFileManagerView {
    static func restoredTabs(forKey key: String, fallback: URL, store: PortablePreferences = .shared) -> RestoredFilePaneTabs {
        let fallbackTab = FilePaneTab(directory: fallback)
        guard
            let data = store.data(forKey: key),
            let snapshot = try? JSONDecoder().decode(PersistedFilePaneTabs.self, from: data)
        else {
            return RestoredFilePaneTabs(tabs: [fallbackTab], activeIndex: 0)
        }

        let indexedTabs = snapshot.paths.enumerated().compactMap { index, path -> (Int, FilePaneTab)? in
            guard !path.isEmpty else { return nil }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if let safeParent = safeRestorationParentForTabs(forPrivacyProtectedUserDirectory: url) {
                return (index, FilePaneTab(directory: safeParent))
            }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            return (index, FilePaneTab(directory: url))
        }

        guard !indexedTabs.isEmpty else {
            return RestoredFilePaneTabs(tabs: [fallbackTab], activeIndex: 0)
        }

        let requestedIndex = min(max(snapshot.activeIndex, 0), snapshot.paths.count - 1)
        let activeIndex = indexedTabs.indices.min {
            abs(indexedTabs[$0].0 - requestedIndex) < abs(indexedTabs[$1].0 - requestedIndex)
        } ?? 0
        return RestoredFilePaneTabs(tabs: indexedTabs.map(\.1), activeIndex: activeIndex)
    }

    static func startupDirectory(_ configuredURL: URL?) -> URL? {
        guard let configuredURL else { return nil }
        let url = configuredURL.standardizedFileURL

        if PrivacyProtectedDirectories.enclosingProtectedDirectory(for: url) != nil {
            return url
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return url
    }

    static func startupTabs(_ configuredURLs: [URL]) -> RestoredFilePaneTabs? {
        let tabs = configuredURLs.compactMap { url -> FilePaneTab? in
            guard let directory = startupDirectory(url) else { return nil }
            return FilePaneTab(directory: directory)
        }
        guard !tabs.isEmpty else { return nil }
        return RestoredFilePaneTabs(tabs: tabs, activeIndex: 0)
    }

    private static func safeRestorationParentForTabs(forPrivacyProtectedUserDirectory url: URL) -> URL? {
        guard let protectedDirectory = PrivacyProtectedDirectories.enclosingProtectedDirectory(for: url) else {
            return nil
        }
        return protectedDirectory.deletingLastPathComponent().standardizedFileURL
    }

    func tabs(for paneID: BrowserPaneID) -> [FilePaneTab] {
        switch paneID {
        case .left: leftTabs
        case .right: rightTabs
        case .bottomLeft: bottomLeftTabs
        case .bottomRight: bottomRightTabs
        }
    }

    func activeTabID(for paneID: BrowserPaneID) -> FilePaneTab.ID {
        switch paneID {
        case .left: leftActiveTabID
        case .right: rightActiveTabID
        case .bottomLeft: bottomLeftActiveTabID
        case .bottomRight: bottomRightActiveTabID
        }
    }

    func activeTabIndex(for paneID: BrowserPaneID) -> Int {
        let paneTabs = tabs(for: paneID)
        let activeID = activeTabID(for: paneID)
        return paneTabs.firstIndex { $0.id == activeID } ?? 0
    }

    func activeTabDirectory(for paneID: BrowserPaneID) -> URL {
        let paneTabs = tabs(for: paneID)
        let index = activeTabIndex(for: paneID)
        guard paneTabs.indices.contains(index) else {
            return URL(fileURLWithPath: NSHomeDirectory())
        }
        return paneTabs[index].directory
    }

    func setActiveTabID(_ id: FilePaneTab.ID, for paneID: BrowserPaneID) {
        switch paneID {
        case .left:
            leftActiveTabID = id
        case .right:
            rightActiveTabID = id
        case .bottomLeft: bottomLeftActiveTabID = id
        case .bottomRight: bottomRightActiveTabID = id
        }
    }

    func setTabs(_ tabs: [FilePaneTab], for paneID: BrowserPaneID) {
        switch paneID {
        case .left:
            leftTabs = tabs
        case .right:
            rightTabs = tabs
        case .bottomLeft: bottomLeftTabs = tabs
        case .bottomRight: bottomRightTabs = tabs
        }
    }

    func switchToTab(_ tab: FilePaneTab, in paneID: BrowserPaneID) {
        let sourceID = activeTabID(for: paneID)
        let model = modelForPane(paneID)
        guard sourceID != tab.id else {
            activePane = paneID
            focusFilePane()
            model.cancelPendingNavigation()
            return
        }
        guard editorSession.close(ifOwning: paneID) else { return }
        activePane = paneID
        activeArea = .files
        updateActiveTabDirectory(model.currentDirectory, for: paneID)
        guard let destination = tabs(for: paneID).first(where: { $0.id == tab.id }) else { return }
        let paneTabs = tabsBinding(for: paneID)
        let activeID = activeTabBinding(for: paneID)
        let storageKey = tabStorageKey(for: paneID)
        model.navigate(to: destination.directory, recordsHistory: false, pendingTabID: destination.id, beforeCommit: {
            guard activeID.wrappedValue == sourceID,
                  paneTabs.wrappedValue.contains(where: { $0.id == destination.id }) else { return false }
            activeID.wrappedValue = destination.id
            return true
        }, onSuccess: { [weak model] in
            guard let model else { return }
            Self.persistNavigationTab(directory: model.currentDirectory, tabs: paneTabs, activeID: activeID.wrappedValue, key: storageKey)
        })
    }

    func openNewTab(in paneID: BrowserPaneID? = nil) {
        let paneID = paneID ?? activePane
        guard editorSession.close(ifOwning: paneID) else { return }
        modelForPane(paneID).cancelPendingNavigation()
        updateActiveTabDirectory(modelForPane(paneID).currentDirectory, for: paneID)
        var paneTabs = tabs(for: paneID)
        let directory = modelForPane(paneID).currentDirectory
        let tab = FilePaneTab(directory: directory)
        paneTabs.append(tab)
        setTabs(paneTabs, for: paneID)
        setActiveTabID(tab.id, for: paneID)
        activePane = paneID
        activeArea = .files
        persistTabs(for: paneID)
    }

    func closeActiveTab(in paneID: BrowserPaneID? = nil) {
        let paneID = paneID ?? activePane
        var paneTabs = tabs(for: paneID)
        guard paneTabs.count > 1 else {
            closeSingleTabPaneIfPossible(paneID)
            return
        }
        guard editorSession.close(ifOwning: paneID) else { return }

        let model = modelForPane(paneID)
        let closingID = activeTabID(for: paneID)
        let closingIndex = activeTabIndex(for: paneID)
        paneTabs.remove(at: closingIndex)
        let nextIndex = min(closingIndex, paneTabs.count - 1)
        let nextTab = paneTabs[nextIndex]
        let tabsBinding = tabsBinding(for: paneID)
        let activeID = activeTabBinding(for: paneID)
        let storageKey = tabStorageKey(for: paneID)
        activePane = paneID
        activeArea = .files
        model.navigate(to: nextTab.directory, recordsHistory: false, pendingTabID: nextTab.id, beforeCommit: {
            let currentTabs = tabsBinding.wrappedValue
            guard activeID.wrappedValue == closingID,
                  currentTabs.contains(where: { $0.id == nextTab.id }) else { return false }
            tabsBinding.wrappedValue = currentTabs.filter { $0.id != closingID }
            activeID.wrappedValue = nextTab.id
            return true
        }, onSuccess: { [weak model] in
            guard let model else { return }
            Self.persistNavigationTab(directory: model.currentDirectory, tabs: tabsBinding, activeID: activeID.wrappedValue, key: storageKey)
        })
    }

    private static func persistNavigationTab(directory: URL, tabs: Binding<[FilePaneTab]>, activeID: FilePaneTab.ID, key: String) {
        var currentTabs = tabs.wrappedValue
        guard let index = currentTabs.firstIndex(where: { $0.id == activeID }) else { return }
        currentTabs[index].directory = directory.standardizedFileURL
        tabs.wrappedValue = currentTabs
        persistTabs(currentTabs, activeIndex: index, key: key)
    }

    func closeSingleTabPaneIfPossible(_ paneID: BrowserPaneID) {
        let panes = visiblePaneIDs
        guard panes.count == 2, panes.contains(paneID),
              let other = panes.first(where: { $0 != paneID }) else { return }
        guard editorSession.close() else { return }
        activePane = other
        activeArea = .files
        if isSplitViewVisible {
            setSplitViewVisible(false)
        } else {
            setHorizontalSplitVisible(false)
        }
    }

    func selectAdjacentTab(delta: Int, in paneID: BrowserPaneID? = nil) {
        let paneID = paneID ?? activePane
        guard let tab = FilePaneTab.adjacent(
            in: tabs(for: paneID), activeID: activeTabID(for: paneID),
            pendingID: modelForPane(paneID).pendingNavigationTabID, delta: delta
        ) else { return }
        switchToTab(tab, in: paneID)
    }

    func updateActiveTabDirectory(_ directory: URL, for paneID: BrowserPaneID) {
        var paneTabs = tabs(for: paneID)
        guard !paneTabs.isEmpty else {
            let tab = FilePaneTab(directory: directory)
            setTabs([tab], for: paneID)
            setActiveTabID(tab.id, for: paneID)
            persistTabs(for: paneID)
            return
        }

        let index = activeTabIndex(for: paneID)
        guard paneTabs.indices.contains(index) else { return }
        let standardizedDirectory = directory.standardizedFileURL
        guard paneTabs[index].directory != standardizedDirectory else { return }
        paneTabs[index].directory = standardizedDirectory
        setTabs(paneTabs, for: paneID)
        persistTabs(for: paneID)
    }

    func persistTabs(for paneID: BrowserPaneID) {
        let paneTabs = tabs(for: paneID)
        guard !paneTabs.isEmpty else { return }
        Self.persistTabs(paneTabs, activeIndex: activeTabIndex(for: paneID), key: tabStorageKey(for: paneID))
    }

    private static func persistTabs(_ paneTabs: [FilePaneTab], activeIndex: Int, key: String) {
        let snapshot = PersistedFilePaneTabs(
            paths: paneTabs.map(\.directory.path),
            activeIndex: activeIndex
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        PortablePreferences.shared.set(data, forKey: key)
    }

    func tabStorageKey(for paneID: BrowserPaneID) -> String {
        "TerminalFileManager.\(paneID.rawValue)Tabs"
    }

    func directoryStorageKey(for paneID: BrowserPaneID) -> String {
        "TerminalFileManager.\(paneID.rawValue)Directory"
    }

    func tabsBinding(for pane: BrowserPaneID) -> Binding<[FilePaneTab]> {
        switch pane {
        case .left: $leftTabs
        case .right: $rightTabs
        case .bottomLeft: $bottomLeftTabs
        case .bottomRight: $bottomRightTabs
        }
    }

    func activeTabBinding(for pane: BrowserPaneID) -> Binding<FilePaneTab.ID> {
        switch pane {
        case .left: $leftActiveTabID
        case .right: $rightActiveTabID
        case .bottomLeft: $bottomLeftActiveTabID
        case .bottomRight: $bottomRightActiveTabID
        }
    }
}
#endif
