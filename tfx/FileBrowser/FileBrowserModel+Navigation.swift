#if os(macOS)
import Foundation

extension FileBrowserModel {
    var canGoBack: Bool {
        navigationHistory.canGoBack
    }

    var canGoForward: Bool {
        navigationHistory.canGoForward
    }

    var canGoUp: Bool {
        currentDirectory.deletingLastPathComponent() != currentDirectory
    }

    func navigate(
        to directory: URL,
        recordsHistory: Bool = true,
        opensParentForFiles: Bool = false,
        expandsTarget: Bool = true,
        selecting selectionURL: URL? = nil,
        updatesFolderTreeSelection: Bool = true,
        anchorsFolderTreeToTop: Bool = true,
        beforeCommit: (() -> Bool)? = nil,
        onSuccess: (() -> Void)? = nil
    ) {
        cancelPendingNavigation()
        let generation = navigationGeneration
        let cancellation = DirectoryLoadCancellation()
        navigationCancellation = cancellation
        let validate = navigationValidator
        navigationCompletion = { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(error):
                self.show(error)
            case let .success(destination):
                guard beforeCommit?() ?? true else { return }
                if destination.url != self.currentDirectory.standardizedFileURL {
                    self.commitNavigation(
                        to: destination.url, isArchive: destination.isArchive,
                        recordsHistory: recordsHistory, expandsTarget: expandsTarget,
                        selecting: selectionURL, updatesFolderTreeSelection: updatesFolderTreeSelection,
                        anchorsFolderTreeToTop: anchorsFolderTreeToTop
                    )
                }
                onSuccess?()
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard !cancellation.isCancelled else { return }
            let result = Result {
                let candidate: URL
                if opensParentForFiles {
                    candidate = FileBrowserExternalActions.directoryURLForNavigation(directory)
                        ?? directory.deletingLastPathComponent()
                } else {
                    candidate = directory
                }
                guard !cancellation.isCancelled else { throw CancellationError() }
                return try validate(candidate)
            }
            guard !cancellation.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled,
                      self.navigationGeneration == generation else { return }
                let completion = self.navigationCompletion
                self.navigationCompletion = nil
                self.navigationCancellation = nil
                completion?(result)
            }
        }
    }

    func cancelPendingNavigation() {
        navigationGeneration += 1
        navigationCancellation?.cancel()
        navigationCancellation = nil
        navigationCompletion = nil
    }

    private func commitNavigation(
        to target: URL, isArchive: Bool, recordsHistory: Bool, expandsTarget: Bool,
        selecting selectionURL: URL?, updatesFolderTreeSelection: Bool,
        anchorsFolderTreeToTop: Bool
    ) {
        // Set before any @Published write so the folder tree's
        // `.onChange` observers see the right anchor mode.
        folderTreeScrollsToTopOnChange = anchorsFolderTreeToTop

        if searchesSubfolders {
            searchesSubfolders = false
        } else {
            stopSubfolderSearch()
        }

        if !searchText.isEmpty {
            searchText = ""
        }

        if recordsHistory {
            navigationHistory.recordNavigation(from: currentDirectory)
        }

        currentDirectory = target
        if updatesFolderTreeSelection, !isArchive {
            folderTreeSelection = target
            folderTreeSelectionSection = .tree
        }
        clearDropTargetDirectory(nil)
        setPaneDropTarget(false)
        mouseRangeSelectionState = nil
        mouseBlankSelectionState = nil
        cancelFolderTreeSpringExpansion()
        clearSelection()
        // A type-ahead prefix belongs to the listing it was typed in.
        typeSelectBuffer = ""
        typeSelectDisplayClearWork?.cancel()
        typeSelectDisplayClearWork = nil
        if !typeSelectDisplay.isEmpty {
            typeSelectDisplay = ""
        }
        pendingFileSelectionURL = selectionURL?.standardizedFileURL
        if !isArchive {
            // The folder tree mirrors the file listing: only the
            // path to the new target stays open, everything the
            // user expanded while browsing elsewhere collapses.
            collapseFoldersOutsidePath(to: target)
            expandAncestors(of: target)
            if expandsTarget {
                // Expand only — the `reload()` below scans the
                // same directory and seeds the folder-tree cache
                // from its results, so a separate `loadChildren`
                // enumeration would hit the disk twice.
                markFolderExpanded(target)
            }
        }
        reload()
    }

    func goBack() {
        var history = navigationHistory
        guard let previous = history.previous(from: currentDirectory) else {
            cancelPendingNavigation()
            return
        }
        navigate(to: previous, recordsHistory: false, beforeCommit: { [weak self] in
            self?.navigationHistory = history
            return self != nil
        })
    }

    func goForward() {
        var history = navigationHistory
        guard let next = history.next(from: currentDirectory) else {
            cancelPendingNavigation()
            return
        }
        navigate(to: next, recordsHistory: false, beforeCommit: { [weak self] in
            self?.navigationHistory = history
            return self != nil
        })
    }

    func goUp() {
        let previousDirectory = currentDirectory.standardizedFileURL
        let parent = previousDirectory.deletingLastPathComponent()
        guard parent != previousDirectory else {
            cancelPendingNavigation()
            return
        }
        navigate(to: parent, selecting: previousDirectory)
    }
}

nonisolated struct FileBrowserNavigationDestination: Sendable {
    let url: URL
    let isArchive: Bool

    static func validate(_ directory: URL) throws -> Self {
        if let target = FileBrowserExternalActions.directoryURLForNavigation(directory) {
            return Self(url: target, isArchive: false)
        }
        let target = directory.standardizedFileURL
        if let location = ZipArchiveBrowser.location(for: target) {
            let reader = try ZipArchiveReader(url: location.archiveURL)
            let prefix = location.innerPath + "/"
            guard location.isRoot || reader.entries.contains(where: {
                ($0.name == location.innerPath && $0.isDirectory) || $0.name.hasPrefix(prefix)
            }) else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: target.path])
            }
            return Self(url: target, isArchive: true)
        }
        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: target.path])
    }
}
#endif
