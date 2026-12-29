#if os(macOS)
import AppKit
import Foundation

extension FileBrowserModel {
    func copySelectedItems() {
        setInternalClipboard(FileBrowserClipboardActions.clipboard(for: selectedItems, operation: .copy))
    }

    func cutSelectedItems() {
        let selectedItems = self.selectedItems
        guard !selectedItems.contains(where: { ZipArchiveBrowser.canCopyFromArchive($0.url) }) else {
            setInternalClipboard(FileBrowserClipboardActions.clipboard(for: selectedItems, operation: .copy))
            return
        }
        setInternalClipboard(FileBrowserClipboardActions.clipboard(for: selectedItems, operation: .move))
    }

    /// The pane-local clipboard, or nil when the system pasteboard
    /// has been written by anyone since this pane's copy/cut. The
    /// pane-local snapshot exists so zip-archive-internal copies
    /// survive (their URLs aren't real files the pasteboard round-
    /// trips), but it must never shadow fresher pasteboard content:
    /// without this check, "copy in one pane / Finder, paste in a
    /// pane that had its own older copy" pasted the stale snapshot.
    /// Detecting staleness drops the snapshot for good.
    func validatedInternalClipboard() -> FileClipboard? {
        guard let clipboard else { return nil }
        guard clipboardPasteboardChangeCount == NSPasteboard.general.changeCount else {
            setInternalClipboard(nil)
            return nil
        }
        if clipboard.operation == .move {
            guard let current = FileBrowserExternalActions.fileClipboardFromPasteboard(),
                  current.operation == .move,
                  current.urls.map(\.standardizedFileURL) == clipboard.urls.map(\.standardizedFileURL) else {
                setInternalClipboard(nil)
                return nil
            }
        }
        return clipboard
    }

    private func setInternalClipboard(_ newValue: FileClipboard?) {
        clipboard = newValue
        clipboardPasteboardChangeCount = newValue == nil ? nil : NSPasteboard.general.changeCount
    }

    func pasteItems() {
        pasteItems(into: currentDirectory)
    }

    func pasteItemsMoving() {
        pasteItems(into: currentDirectory, forcedOperation: .move)
    }

    /// Cmd+Shift+V style paste. Ignores RTF / image / CSV /
    /// URL detection and forces the plain-text representation
    /// of whatever is on the clipboard into a `.txt` file.
    /// When the clipboard holds rich text, NSPasteboard's
    /// `.string` type already exposes the rendered text-only
    /// form, so this drops formatting cleanly. Returns silently
    /// when no text is on the clipboard at all (e.g. only files
    /// or a raw image were copied).
    func pasteAsText() {
        pasteAsText(into: currentDirectory)
    }

    func pasteAsText(into directory: URL) {
        guard let source = FileBrowserClipboardContent.plainTextSource() else { return }
        pasteClipboardContent(source: source, into: directory)
    }

    func pasteItems(into targetDirectory: URL) {
        pasteItems(into: targetDirectory, forcedOperation: nil)
    }

    private func pasteItems(into targetDirectory: URL, forcedOperation: FileClipboard.Operation?) {
        if let fileClipboard = validatedInternalClipboard() ?? FileBrowserExternalActions.fileClipboardFromPasteboard(defaultOperation: forcedOperation ?? .copy),
           !fileClipboard.urls.isEmpty {
            pasteFileClipboard(fileClipboard, into: targetDirectory, forcedOperation: forcedOperation)
            return
        }

        // No file URLs on the pasteboard — fall through to the
        // "create a file from clipboard content" path. The
        // generic detector picks the most natural shape (image,
        // CSV, URL, RTF, plain text). HTML is intentionally
        // skipped here and reserved for the Paste Special menu
        // so a Cmd+V on a Word selection lands as `.rtf` rather
        // than a wrapped HTML blob.
        guard let source = FileBrowserClipboardContent.defaultSource() else { return }
        pasteClipboardContent(source: source, into: targetDirectory)
    }

    private func pasteFileClipboard(
        _ clipboard: FileClipboard,
        into targetDirectory: URL,
        forcedOperation: FileClipboard.Operation?
    ) {
        var clipboard = clipboard
        if let forcedOperation {
            clipboard = FileClipboard(urls: clipboard.urls, operation: forcedOperation)
        }

        let pasteboardGeneration = NSPasteboard.general.changeCount
        prepareFileTransfer(clipboard, into: targetDirectory) { model, plan, operation in
            let kind: FileOperationProgressViewModel.Kind = clipboard.operation == .copy ? .copying : .moving
            model.runFileOperation(kind: kind, requests: plan.requests, preparedOperation: operation) { [weak self = model] added, removed in
                // Remove completed sources from the original cut payload so a
                // later paste cannot repeat them if their paths are recreated.
                if plan.shouldClearClipboard, !removed.isEmpty,
                   NSPasteboard.general.changeCount == pasteboardGeneration,
                   let current = FileBrowserExternalActions.fileClipboardFromPasteboard(),
                   current.operation == .move,
                   current.urls.map(\.standardizedFileURL) == clipboard.urls.map(\.standardizedFileURL) {
                    let moved = Set(removed.map(\.standardizedFileURL))
                    let remaining = clipboard.urls.filter { !moved.contains($0.standardizedFileURL) }
                    self?.setInternalClipboard(nil)
                    if remaining.isEmpty {
                        FileBrowserExternalActions.clearPasteboardAfterMovePaste(of: clipboard.urls, expectedChangeCount: pasteboardGeneration)
                    } else {
                        FileBrowserExternalActions.writeFileURLsToPasteboard(remaining, operation: .move)
                    }
                }
                guard let self else { return }
                for directory in plan.affectedDirectories {
                    self.refreshFolderChildren(directory)
                }
                self.updateCurrentDirectoryItems(adding: added, removing: removed, selecting: added)
                self.notifyDirectoriesChanged(Array(plan.affectedDirectories), removedURLs: removed)
            }
        }
    }

    // Planning includes filesystem probes and conflict resolution. Keep probes
    // off the main thread and retain the captured request until it is submitted.
    private static let transferPlanningQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tfx.transfer-planning"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    func prepareFileTransfer(
        _ clipboard: FileClipboard,
        into directory: URL,
        onDiscard: (() -> Void)? = nil,
        completion: @escaping (FileBrowserModel, FilePasteOperationPlan, FileOperationProgressViewModel) -> Void
    ) {
        let queue = Self.transferPlanningQueue
        guard FileOperationRegistry.shared.canAcceptOperation(), FileOperationRegistry.shared.beginPreparation() else {
            show(NSError(domain: "tfx.FileTransfer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Too many pending file operations. Try again later.")
            ]))
            onDiscard?()
            return
        }
        let kind: FileOperationProgressViewModel.Kind = clipboard.operation == .move ? .moving : .copying
        let operation = FileOperationProgressViewModel(kind: kind, progress: Progress(totalUnitCount: 1))
        operation.sourceURLs = clipboard.urls
        operation.destinationURLs = [directory]
        activeOperations.append(operation)
        queue.addOperation {
            var plannedRequests: [FileOperationRequest] = []
            let result = Result {
                try FileBrowserFileOperations.pasteOperationPlan(clipboard, into: directory, progress: operation.progress) {
                    plannedRequests = $0
                }
            }
            let requests = plannedRequests
            DispatchQueue.main.async {
                var logsDiscard = false
                defer { if !logsDiscard { FileOperationRegistry.shared.endPreparation() } }
                func discard(_ state: FileOperationProgressViewModel.State, errors: [String] = []) {
                    operation.finish(state: state, errors: errors)
                    self.activeOperations.removeAll { $0 === operation }
                    onDiscard?()
                    guard case .move = clipboard.operation else { return }
                    logsDiscard = true
                    let result: String
                    if case .failed = state { result = "failed" } else { result = "cancelled" }
                    queue.addOperation {
                        let items = clipboard.urls.map { source in
                            let request = requests.first { $0.sourceURL == source }
                            let requested = directory.appendingPathComponent(source.lastPathComponent)
                            let conflict: String
                            if request?.isSkipped == true { conflict = "skip" }
                            else if request?.shouldReplaceDestination == true { conflict = "replace" }
                            else if let request, request.destinationURL != requested { conflict = "rename" }
                            else { conflict = "none" }
                            return FileOperationLog.Item(source: source.path, requestedDestination: requested.path,
                                actualDestination: nil, conflict: conflict, result: request?.isSkipped == true ? "skipped" : result)
                        }
                        let logError = FileOperationLog.write(kind: "move", items: items, result: result)
                        DispatchQueue.main.async {
                            FileOperationRegistry.shared.endPreparation()
                            if let logError { self.showFileOperationLogError(logError) }
                        }
                    }
                }
                guard !FileOperationRegistry.shared.isTerminating, !operation.progress.isCancelled else {
                    discard(.cancelled)
                    return
                }
                switch result {
                case .success(let plan):
                    if let plan { completion(self, plan, operation) } else { discard(.cancelled) }
                case .failure(let error):
                    self.show(error)
                    discard(.failed, errors: [error.localizedDescription])
                }
            }
        }
    }

    /// Materialize a non-file clipboard payload (image, CSV,
    /// URL, RTF, HTML, plain text) into a new file under
    /// `directory`, surface it in the file list, and start
    /// inline rename so the user can replace the localized
    /// "clipboard" placeholder name immediately.
    func pasteClipboardContent(source: ClipboardContentSource, into directory: URL) {
        guard ZipArchiveBrowser.location(for: directory) == nil else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }

        let baseName = DefaultPlaceholderNames.clipboardBaseName()
        do {
            let fileURL = try FileBrowserClipboardContent.writeFile(source, in: directory, baseName: baseName)
            FileOperationHistory.shared.invalidate("Creating a file from the clipboard cannot be undone.")
            refreshFolderChildren(directory)
            updateCurrentDirectoryItems(
                adding: [fileURL],
                removing: [],
                selecting: [fileURL]
            )
            notifyDirectoriesChanged([directory.standardizedFileURL])
            beginInlineNameEdit(url: fileURL, mode: .newItem)
        } catch {
            show(error)
        }
    }
}

#endif
