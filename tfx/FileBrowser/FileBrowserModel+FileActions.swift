#if os(macOS)
import Foundation
import UniformTypeIdentifiers

extension FileBrowserModel {
    func createFolder() {
        guard ZipArchiveBrowser.location(for: currentDirectory) == nil else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }

        let targetDirectory = currentDirectory.standardizedFileURL
        do {
            // Use the modal name-input dialog (matches the
            // pre-inline-edit behavior): the user types a name
            // into an `NSAlert`-hosted text field and presses OK,
            // then we create the folder with that name.
            guard let result = try FileBrowserFileOperations.createFolder(in: targetDirectory) else { return }
            FileOperationHistory.shared.invalidate("Creating a folder cannot be undone.")
            let folderURL = result.folderURL
            refreshFolderChildren(targetDirectory)
            if self.currentDirectory.standardizedFileURL == targetDirectory {
                updateCurrentDirectoryItems(adding: [folderURL], selecting: [folderURL])
            }
            notifyDirectoriesChanged([result.affectedDirectory])
        } catch {
            show(error)
        }
    }

    func createFile() {
        guard ZipArchiveBrowser.location(for: currentDirectory) == nil else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }

        do {
            guard let result = try FileBrowserFileOperations.createFile(named: DefaultPlaceholderNames.untitledFileName(), in: currentDirectory) else { return }
            FileOperationHistory.shared.invalidate("Creating a file cannot be undone.")
            updateCurrentDirectoryItems(adding: [result.fileURL], selecting: [result.fileURL])
            notifyDirectoriesChanged([result.affectedDirectory])
            beginInlineNameEdit(url: result.fileURL, mode: .newItem)
        } catch {
            show(error)
        }
    }

    func renameSelectedItem() {
        guard selectedItemIDs.count == 1, let selectedItem = primarySelectedItem else { return }
        guard !ZipArchiveBrowser.canCopyFromArchive(selectedItem.url) else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }

        beginInlineNameEdit(url: selectedItem.url, mode: .rename)
    }

    func beginInlineNameEdit(url: URL, mode: InlineNameEdit.Mode) {
        let standardizedURL = url.standardizedFileURL
        inlineNameEdit = InlineNameEdit(
            url: standardizedURL,
            originalName: standardizedURL.lastPathComponent,
            text: standardizedURL.lastPathComponent,
            mode: mode
        )
        setSelectionState(
            selectedItemIDs: [standardizedURL],
            primarySelectedItemID: standardizedURL,
            selectionAnchorItemID: standardizedURL,
            isParentDirectorySelected: false
        )
    }

    func setInlineNameEditText(_ text: String) {
        guard var edit = inlineNameEdit else { return }
        // Suppress no-op writes. SwiftUI's TextField fires its
        // binding setter once on mount with the SAME text it
        // just read via the getter; without this guard the
        // model would publish a change, SwiftUI would re-render
        // the row, the TextField would re-mount, fire its
        // setter again — an infinite loop that manifests as
        // continuous "Publishing changes from within view
        // updates" warnings + AttributeGraph cycle, and causes
        // the inline-name edit to appear to auto-commit on
        // creation.
        guard edit.text != text else { return }
        edit.text = text
        inlineNameEdit = edit
    }

    func commitInlineNameEdit() {
        commitInlineNameEdit(text: inlineNameEdit?.text)
    }

    func commitInlineNameEdit(text: String?) {
        guard let edit = inlineNameEdit else { return }
        // `edit.url` is standardized at `beginInlineNameEdit`, so
        // it already matches `allItemLookup`'s key shape.
        guard let item = allItemLookup[edit.url] else {
            inlineNameEdit = nil
            return
        }

        let trimmed = (text ?? edit.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelInlineNameEdit()
            return
        }
        guard trimmed != edit.originalName else {
            inlineNameEdit = nil
            if edit.mode == .newItem {
                let affectedDirectory = edit.url.deletingLastPathComponent().standardizedFileURL
                if FileBrowserExternalActions.isDirectory(edit.url) {
                    refreshFolderChildren(affectedDirectory)
                }
                notifyDirectoriesChanged([affectedDirectory])
            }
            return
        }

        inlineNameEdit = nil
        performFileMutation {
            let before = SafeFileCopier.currentStamp(item.url)
            let parent = SafeFileCopier.currentStamp(item.url.deletingLastPathComponent())
            let requested = item.url.deletingLastPathComponent().appendingPathComponent(trimmed)
            let outcome = Result { try FileBrowserFileOperations.rename(item, to: trimmed) }
            var logError: String?
            switch outcome {
            case .success(let result):
                if let result {
                    let receipt = FileOperationHistory.receipt(source: result.sourceURL, destination: result.destinationURL,
                        before: before, sourceParent: parent, destinationParent: parent)
                    FileOperationHistory.shared.record(receipt.map { [$0] } ?? [], eligible: receipt != nil)
                    logError = FileOperationLog.write(kind: "rename", items: [
                        .init(source: item.url.path, requestedDestination: requested.path,
                              actualDestination: result.destinationURL.path,
                              conflict: result.destinationURL == requested ? "none" : "rename", result: "moved")
                    ], result: "completed")
                }
            case .failure:
                logError = FileOperationLog.write(kind: "rename", items: [
                    .init(source: item.url.path, requestedDestination: requested.path,
                          actualDestination: nil, conflict: "none", result: "failed")
                ], result: "failed")
            }
            let completedLogError = logError
            DispatchQueue.main.async {
                switch outcome {
                case .success(let result):
                    guard let result else { return }
                    if let completedLogError { self.showFileOperationLogError(completedLogError) }
                    self.refreshFolderChildren(result.affectedDirectory)
                    self.updateCurrentDirectoryItems(adding: [result.destinationURL], removing: [result.sourceURL], selecting: [result.destinationURL])
                    self.notifyDirectoriesChanged([result.affectedDirectory], removedURLs: [result.sourceURL])
                case .failure(let error):
                    self.show(error)
                    if let completedLogError { self.showFileOperationLogError(completedLogError) }
                }
            }
        }
    }

    func cancelInlineNameEdit() {
        // Dismiss the inline-edit overlay without altering the
        // file on disk. This matches Finder: pressing Escape
        // during a "New File" / "New Folder" inline edit keeps
        // the just-created item with its default name; only an
        // explicit Delete (or trashing the file) removes it.
        // For `.rename` the file simply keeps its original name
        // because we never issued the rename.
        guard inlineNameEdit != nil else { return }
        inlineNameEdit = nil
    }

    func moveSelectedItemsToTrash() {
        let itemsToTrash = selectedItems
        guard !itemsToTrash.contains(where: { ZipArchiveBrowser.canCopyFromArchive($0.url) }) else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }

        performFileMutation {
            let outcome = Result { try FileBrowserFileOperations.moveToTrash(itemsToTrash) }
            DispatchQueue.main.async {
                let directories = Set(itemsToTrash.map { $0.url.deletingLastPathComponent().standardizedFileURL })
                switch outcome {
                case .success(let result):
                    guard let result else { return }
                    FileOperationHistory.shared.invalidate("Moving items to Trash cannot be undone.")
                    for directory in result.affectedDirectories { self.refreshFolderChildren(directory) }
                    self.updateCurrentDirectoryItems(removing: result.removedURLs)
                    self.notifyDirectoriesChanged(Array(result.affectedDirectories), removedURLs: result.removedURLs)
                case .failure(let error):
                    FileOperationHistory.shared.invalidate("A Trash operation may have changed files and cannot be undone.")
                    self.show(error)
                    if directories.contains(self.currentDirectory.standardizedFileURL) { self.reload() }
                    self.notifyDirectoriesChanged(Array(directories))
                }
            }
        }
    }

    private static let mutationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tfx.file-mutations"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private func performFileMutation(_ work: @escaping @Sendable () -> Void) {
        let queue = Self.mutationQueue
        guard FileOperationRegistry.shared.beginPreparation() else {
            show(NSError(domain: "tfx.FileTransfer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Too many pending file operations. Try again later.")
            ]))
            return
        }
        queue.addOperation {
            if !FileOperationRegistry.shared.isTerminating { work() }
            DispatchQueue.main.async { FileOperationRegistry.shared.endPreparation() }
        }
    }

    func compressSelectedItemsToZip() {
        let itemsToArchive = selectedItems
        guard ZipArchiveBrowser.location(for: currentDirectory) == nil else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }
        guard !isArchiveOperationInProgress else { return }
        isArchiveOperationInProgress = true

        // `ditto` runs until the whole tree is compressed —
        // seconds to minutes for large folders. Run it off the
        // main thread so the app doesn't beachball, then hop
        // back for the item-list bookkeeping.
        let directory = currentDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Result {
                try FileBrowserFileOperations.createZipArchive(from: itemsToArchive, in: directory)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isArchiveOperationInProgress = false
                switch outcome {
                case let .success(result):
                    guard let result else { return }
                    FileOperationHistory.shared.invalidate("Creating an archive cannot be undone.")
                    self.updateCurrentDirectoryItems(
                        adding: [result.archiveURL],
                        selecting: [result.archiveURL]
                    )
                    self.notifyDirectoriesChanged([result.affectedDirectory])
                case let .failure(error):
                    self.show(error)
                }
            }
        }
    }

    func extractZipArchive(_ item: FileItem) {
        guard item.isZipArchive else { return }
        guard !isBrowsingArchive else {
            show(ZipArchiveBrowserError.unsupportedWrite)
            return
        }
        guard !isArchiveOperationInProgress else { return }
        isArchiveOperationInProgress = true

        let directory = currentDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Result {
                try FileBrowserFileOperations.extractZipArchive(item.url, into: directory)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isArchiveOperationInProgress = false
                switch outcome {
                case let .success(result):
                    guard let result else { return }
                    FileOperationHistory.shared.invalidate("Extracting an archive cannot be undone.")
                    self.refreshFolderChildren(directory)
                    self.updateCurrentDirectoryItems(
                        adding: [result.extractedURL],
                        selecting: [result.extractedURL]
                    )
                    self.notifyDirectoriesChanged([result.affectedDirectory])
                case let .failure(error):
                    self.show(error)
                }
            }
        }
    }
}

#endif
