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
        pendingTabID: UUID? = nil,
        beforeCommit: (() -> Bool)? = nil,
        onSuccess: (() -> Void)? = nil
    ) {
        guard canLeaveEditor?() ?? true else { return }
        cancelPendingNavigation()
        let generation = navigationGeneration
        let cancellation = DirectoryLoadCancellation()
        navigationCancellation = cancellation
        pendingNavigationTabID = pendingTabID
        pendingNavigationDirectory = directory.standardizedFileURL
        let validate = navigationValidator
        navigationCompletion = { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(error):
                self.show(error)
            case let .success(destination):
                // An editor may have opened while validation was running.
                // A modal save prompt can also allow newer navigation to start.
                guard self.canLeaveEditor?() ?? true,
                      self.navigationGeneration == generation else { return }
                guard beforeCommit?() ?? true else { return }
                let changesPath = destination.url.path != self.currentDirectory.standardizedFileURL.path
                if changesPath || destination.isArchive != self.isBrowsingArchive {
                    self.commitNavigation(
                        to: destination,
                        recordsHistory: recordsHistory && changesPath, expandsTarget: expandsTarget,
                        selecting: selectionURL, updatesFolderTreeSelection: updatesFolderTreeSelection,
                        anchorsFolderTreeToTop: anchorsFolderTreeToTop
                    )
                }
                onSuccess?()
            }
        }
        beginValidation(directory, opensParentForFiles: opensParentForFiles,
                        cancellation: cancellation, generation: generation, validate: validate)
    }

    fileprivate func beginValidation(
        _ directory: URL, opensParentForFiles: Bool = false,
        cancellation: DirectoryLoadCancellation, generation: Int,
        validate: (@Sendable (URL, DirectoryLoadCancellation) throws -> FileBrowserNavigationDestination)?
    ) {
        navigationExecutor.submit(cancellation: cancellation, work: {
            guard !cancellation.isCancelled else { throw CancellationError() }
            if let validate {
                let candidate = opensParentForFiles
                    ? FileBrowserExternalActions.directoryURLForNavigation(directory) ?? directory.deletingLastPathComponent()
                    : directory
                return try validate(candidate, cancellation)
            }
            return try FileBrowserNavigationDestination.validate(
                directory, cancellation: cancellation, opensParentForFiles: opensParentForFiles
            )
        }, completion: { [weak self] result in
            self?.finishValidation(result, cancellation: cancellation, generation: generation)
        })
        let timeout = navigationTimeout
        navigationTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(timeout))
            } catch { return }
            guard let self, self.navigationCancellation === cancellation else { return }
            self.navigationExecutor.discardPending()
            self.finishValidation(.failure(NavigationValidationError.timedOut),
                                  cancellation: cancellation, generation: generation)
            cancellation.cancel()
        }
    }

    private func finishValidation(_ result: Result<FileBrowserNavigationDestination, Error>,
                                  cancellation: DirectoryLoadCancellation, generation: Int) {
        guard navigationGeneration == generation, navigationCancellation === cancellation,
              !cancellation.isCancelled else { return }
        let completion = navigationCompletion
        if navigationCancellationHandler == nil {
            navigationTimeoutTask?.cancel()
            navigationTimeoutTask = nil
            navigationCompletion = nil
            navigationCancellation = nil
            pendingNavigationTabID = nil
            pendingNavigationDirectory = nil
        }
        completion?(result)
    }

    func cancelPendingNavigation() {
        navigationGeneration += 1
        navigationCancellation?.cancel()
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        navigationCancellation = nil
        navigationCompletion = nil
        pendingNavigationTabID = nil
        pendingNavigationDirectory = nil
        navigationExecutor.discardPending()
        let handler = navigationCancellationHandler
        navigationCancellationHandler = nil
        handler?()
    }

    /// Use the already committed source location so the new pane's model
    /// and tabs agree immediately, even while its listing loads.
    func resetForSplit(from source: FileBrowserModel, discardsHistory: Bool = true) {
        cancelPendingNavigation()
        cancelInlineNameEdit()
        dismissError()
        if discardsHistory {
            navigationHistory = FileBrowserNavigationHistory()
        } else if currentDirectory == source.currentDirectory && isBrowsingArchive == source.isBrowsingArchive {
            return
        }
        let destination = FileBrowserNavigationDestination(
            url: source.currentDirectory,
            isArchive: source.isBrowsingArchive
        )
        commitNavigation(
            to: destination, recordsHistory: false, expandsTarget: true,
            selecting: nil, updatesFolderTreeSelection: true, anchorsFolderTreeToTop: true
        )
    }

    func swapDirectories(with other: FileBrowserModel) {
        guard currentDirectory.standardizedFileURL.path != other.currentDirectory.standardizedFileURL.path else { return }
        guard canLeaveEditor?() ?? true, other.canLeaveEditor?() ?? true else { return }
        cancelPendingNavigation()
        other.cancelPendingNavigation()
        let swap = DirectorySwap(first: self, second: other)
        navigationCancellationHandler = { swap.cancel() }
        other.navigationCancellationHandler = { swap.cancel() }
        swap.start()
    }

    fileprivate func commitNavigation(
        to destination: FileBrowserNavigationDestination, recordsHistory: Bool, expandsTarget: Bool,
        selecting selectionURL: URL?, updatesFolderTreeSelection: Bool,
        anchorsFolderTreeToTop: Bool
    ) {
        let target = destination.url
        let isArchive = destination.isArchive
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

        if isBrowsingArchive != isArchive, currentDirectory == target {
            // A replacement at the same URL won't emit a distinct watcher
            // subscription value, so replace the watcher explicitly.
            startWatchingDirectory(target)
        }
        isBrowsingArchive = isArchive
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
        reload(preparedZipListing: destination.preparedZipListing,
               preparedDirectoryURLs: destination.preparedDirectoryURLs)
    }

    func goBack() {
        var history = navigationHistory
        guard let previous = history.previous(from: currentDirectory) else {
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
            return
        }
        navigate(to: parent, selecting: previousDirectory)
    }
}

nonisolated struct FileBrowserNavigationDestination: Sendable {
    let url: URL
    let isArchive: Bool
    var preparedZipListing: ZipDirectoryListing? = nil
    var preparedDirectoryURLs: [URL]? = nil

    static func validate(_ directory: URL, cancellation: DirectoryLoadCancellation = DirectoryLoadCancellation(),
                         opensParentForFiles: Bool = false) throws -> Self {
        guard !cancellation.isCancelled else { throw CancellationError() }
        if let target = FileBrowserExternalActions.directoryURLForNavigation(directory) {
            guard !cancellation.isCancelled else { throw CancellationError() }
            let result = FileBrowserDirectoryReader.loadHeader(for: target, cancellation: cancellation)
            guard case let .success(header) = result else {
                if case let .failure(error) = result { throw error }
                throw CocoaError(.fileReadUnknown)
            }
            return Self(url: target, isArchive: false, preparedDirectoryURLs: header.urls)
        }
        guard !cancellation.isCancelled else { throw CancellationError() }
        if opensParentForFiles {
            return try validate(directory.deletingLastPathComponent(), cancellation: cancellation)
        }
        let target = directory.standardizedFileURL
        if let location = ZipArchiveBrowser.location(for: target) {
            let listing = try ZipArchiveBrowser.prepareDirectory(location, cancellation: cancellation)
            return Self(url: target, isArchive: true, preparedZipListing: listing)
        }
        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: target.path])
    }
}
private enum NavigationValidationError: LocalizedError {
    case timedOut

    var errorDescription: String? {
        String(localized: "Folder navigation timed out. Try again when the volume is available.")
    }
}

/// Limits actual running OS probes, keeping only the latest queued intent.
final class NavigationValidationExecutor {
    private var active = 0
    private var pending: (() -> Void)?

    func discardPending() { pending = nil }

    func submit(cancellation: DirectoryLoadCancellation,
                work: @escaping @Sendable () throws -> FileBrowserNavigationDestination,
                completion: @escaping (Result<FileBrowserNavigationDestination, Error>) -> Void) {
        guard active < 2 else {
            pending = { [weak self] in
                self?.submit(cancellation: cancellation, work: work, completion: completion)
            }
            return
        }
        guard !cancellation.isCancelled else { return }
        active += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                guard !cancellation.isCancelled else { throw CancellationError() }
                return try work()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.active -= 1
                if !cancellation.isCancelled { completion(result) }
                let next = self.pending
                self.pending = nil
                next?()
            }
        }
    }
}

private final class DirectorySwap {
    weak var first: FileBrowserModel?
    weak var second: FileBrowserModel?
    private var destinations: [FileBrowserNavigationDestination?] = [nil, nil]
    private var tokens: [DirectoryLoadCancellation] = []
    private let sourceDirectories: [URL]

    init(first: FileBrowserModel, second: FileBrowserModel) {
        self.first = first
        self.second = second
        sourceDirectories = [first.currentDirectory, second.currentDirectory]
    }

    func start() {
        guard let first, let second else { return }
        let models = [first, second]
        let targets = [second.currentDirectory, first.currentDirectory]
        tokens = [DirectoryLoadCancellation(), DirectoryLoadCancellation()]
        for index in models.indices {
            let model = models[index]
            model.navigationCancellation = tokens[index]
            model.pendingNavigationDirectory = targets[index].standardizedFileURL
            model.navigationCompletion = { [self, weak model] result in
                switch result {
                case let .failure(error):
                    cancel()
                    model?.show(error)
                case let .success(destination):
                    destinations[index] = destination
                    commitIfReady()
                }
            }
            model.beginValidation(targets[index], cancellation: tokens[index],
                                  generation: model.navigationGeneration, validate: model.navigationValidator)
        }
    }

    func cancel() {
        for (index, model) in [first, second].enumerated() {
            guard let model else { continue }
            if index < tokens.count, model.navigationCancellation === tokens[index] {
                model.navigationCancellationHandler = nil
                model.cancelPendingNavigation()
            }
        }
        tokens.forEach { $0.cancel() }
    }

    private func commitIfReady() {
        guard let firstDestination = destinations[0], let secondDestination = destinations[1] else { return }
        guard let first, let second,
              isCurrent(first, second),
              first.canLeaveEditor?() ?? true, second.canLeaveEditor?() ?? true,
              isCurrent(first, second)
        else { cancel(); return }
        first.navigationCancellationHandler = nil
        second.navigationCancellationHandler = nil
        for model in [first, second] {
            model.navigationCancellation = nil
            model.navigationCompletion = nil
            model.pendingNavigationTabID = nil
            model.pendingNavigationDirectory = nil
            model.navigationTimeoutTask?.cancel()
            model.navigationTimeoutTask = nil
        }
        first.commitNavigation(to: firstDestination, recordsHistory: true, expandsTarget: true,
                               selecting: nil, updatesFolderTreeSelection: true, anchorsFolderTreeToTop: true)
        second.commitNavigation(to: secondDestination, recordsHistory: true, expandsTarget: true,
                                selecting: nil, updatesFolderTreeSelection: true, anchorsFolderTreeToTop: true)
    }

    private func isCurrent(_ first: FileBrowserModel, _ second: FileBrowserModel) -> Bool {
        tokens.allSatisfy { !$0.isCancelled }
            && first.navigationCancellation === tokens[0] && second.navigationCancellation === tokens[1]
            && first.currentDirectory == sourceDirectories[0] && second.currentDirectory == sourceDirectories[1]
    }
}
#endif
