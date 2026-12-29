#if os(macOS)
import Darwin
import Foundation

struct FileOperationChange {
    let originModelID: UUID
    let affectedDirectories: Set<URL>
    /// URLs that were removed from their parent directory by
    /// this operation (the source side of a move / a trashed
    /// file, etc.). Other panes pointed at the same parent use
    /// this to drop those rows from their item list immediately
    /// instead of waiting ~250 ms for the directory watcher to
    /// fire a full reload.
    let removedURLs: Set<URL>
}

enum FileOperationNotifier {
    static func notifyDirectoriesChanged(
        _ directories: [URL],
        removedURLs: [URL] = [],
        originModelID: UUID
    ) {
        let affectedDirectories = Set(directories.map(\.standardizedFileURL))
        guard !affectedDirectories.isEmpty else { return }
        let removed = Set(removedURLs.map(\.standardizedFileURL))

        NotificationCenter.default.post(
            name: .fileManagerDirectoriesDidChange,
            object: FileOperationChange(
                originModelID: originModelID,
                affectedDirectories: affectedDirectories,
                removedURLs: removed
            )
        )
    }
}

extension Notification.Name {
    static let pinnedFoldersDidChange = Notification.Name("TerminalFileManager.pinnedFoldersDidChange")
    static let fileManagerDirectoriesDidChange = Notification.Name("TerminalFileManager.directoriesDidChange")
}

struct FilePasteResult {
    let pastedURLs: [URL]
    let removedURLs: [URL]
    let affectedDirectories: Set<URL>
    let shouldClearClipboard: Bool
}

struct FilePasteOperationPlan {
    let requests: [FileOperationRequest]
    let affectedDirectories: Set<URL>
    let shouldClearClipboard: Bool
}

struct FileCreateFolderResult {
    let folderURL: URL
    let affectedDirectory: URL
}

struct FileCreateFileResult {
    let fileURL: URL
    let affectedDirectory: URL
}

struct FileRenameResult {
    let sourceURL: URL
    let destinationURL: URL
    let affectedDirectory: URL
}

struct FileTrashResult {
    let removedURLs: [URL]
    let affectedDirectories: Set<URL>
}

struct FileArchiveCreateResult {
    let archiveURL: URL
    let affectedDirectory: URL
}

struct FileArchiveExtractResult {
    let extractedURL: URL
    let affectedDirectory: URL
}

enum FileArchiveOperationError: LocalizedError {
    case noItems
    case unsupportedArchiveEntry
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .noItems:
            return String(localized: "No items selected.")
        case .unsupportedArchiveEntry:
            return String(localized: "Compressing items inside zip archives is not supported.")
        case let .commandFailed(message):
            return message.isEmpty ? String(localized: "Archive command failed.") : message
        }
    }
}

enum FileBrowserFileOperations {
    static func createFolder(in directory: URL) throws -> FileCreateFolderResult? {
        guard let name = FileOperationPrompt.text(
            title: String(localized: "New Folder"),
            message: String(localized: "Enter a folder name."),
            defaultValue: DefaultPlaceholderNames.untitledFolderName()
        ) else {
            return nil
        }

        return try createFolder(named: name, in: directory)
    }

    static func createFolder(named name: String, in directory: URL) throws -> FileCreateFolderResult? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let folderURL = FileConflictResolver.uniqueDestination(for: trimmed, in: directory)
        try SafeFileCopier.withMutationLock { try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false) }
        return FileCreateFolderResult(folderURL: folderURL, affectedDirectory: directory.standardizedFileURL)
    }

    static func createFile(in directory: URL) throws -> FileCreateFileResult? {
        guard let name = FileOperationPrompt.text(
            title: String(localized: "New File"),
            message: String(localized: "Enter a file name."),
            defaultValue: DefaultPlaceholderNames.untitledFileName()
        ) else {
            return nil
        }

        return try createFile(named: name, in: directory)
    }

    static func createFile(named name: String, in directory: URL) throws -> FileCreateFileResult? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fileURL = FileConflictResolver.uniqueDestination(for: trimmed, in: directory)
        try SafeFileCopier.withMutationLock { try Data().write(to: fileURL, options: .withoutOverwriting) }
        return FileCreateFileResult(fileURL: fileURL, affectedDirectory: directory.standardizedFileURL)
    }

    static func rename(_ item: FileItem) throws -> FileRenameResult? {
        guard let name = FileOperationPrompt.text(
            title: String(localized: "Rename"),
            message: String(localized: "Enter a new name."),
            defaultValue: item.name
        ) else {
            return nil
        }

        return try rename(item, to: name)
    }

    static func rename(_ item: FileItem, to name: String) throws -> FileRenameResult? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != item.name else { return nil }

        let affectedDirectory = item.url.deletingLastPathComponent()
        // Case-only renames (`foo` → `Foo`) need special care on
        // the default case-insensitive APFS volume: the naive
        // `fileExists` probe inside `uniqueDestination` matches
        // the item itself, so the rename silently landed on
        // "Foo 2". When the "occupied" destination is the very
        // file being renamed, use it directly — a same-directory
        // `moveItem` performs the case change fine.
        let directCandidate = affectedDirectory.appendingPathComponent(trimmed)
        let destination: URL
        if let candidateID = (try? directCandidate.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           let sourceID = (try? item.url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           candidateID.isEqual(sourceID) {
            destination = directCandidate
        } else {
            destination = FileConflictResolver.uniqueDestination(for: trimmed, in: affectedDirectory)
        }
        try SafeFileCopier.withMutationLock { try FileManager.default.moveItem(at: item.url, to: destination) }
        return FileRenameResult(
            sourceURL: item.url,
            destinationURL: destination,
            affectedDirectory: affectedDirectory.standardizedFileURL
        )
    }

    static func moveToTrash(_ items: [FileItem]) throws -> FileTrashResult? {
        guard !items.isEmpty else { return nil }

        var removedURLs: [URL] = []
        var affectedDirectories = Set<URL>()

        for item in items {
            var resultingURL: NSURL?
            try SafeFileCopier.withMutationLock { try FileManager.default.trashItem(at: item.url, resultingItemURL: &resultingURL) }
            removedURLs.append(item.url)
            affectedDirectories.insert(item.url.deletingLastPathComponent().standardizedFileURL)
        }

        return FileTrashResult(removedURLs: removedURLs, affectedDirectories: affectedDirectories)
    }

    static func createZipArchive(from items: [FileItem], in directory: URL) throws -> FileArchiveCreateResult? {
        guard !items.isEmpty else {
            throw FileArchiveOperationError.noItems
        }
        guard !items.contains(where: { ZipArchiveBrowser.canCopyFromArchive($0.url) }) else {
            throw FileArchiveOperationError.unsupportedArchiveEntry
        }

        let archiveName = zipArchiveName(for: items)
        let archiveURL = FileConflictResolver.uniqueDestination(for: archiveName, in: directory)
        let staging = try SafeFileCopier.makePrivateDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("archive.zip")
        if items.count == 1, let item = items.first {
            try runArchiveCommand(
                arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", item.url.path, payload.path],
                currentDirectory: nil
            )
        } else {
            let sourceDirectory = staging.appendingPathComponent("sources", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            for item in items {
                let destinationURL = FileConflictResolver.uniqueDestination(for: item.url.lastPathComponent, in: sourceDirectory)
                try SafeFileCopier.copy(from: item.url, to: destinationURL, progress: Progress())
            }
            try runArchiveCommand(
                arguments: ["-c", "-k", "--sequesterRsrc", sourceDirectory.path, payload.path],
                currentDirectory: nil
            )
        }
        try SafeFileCopier.renameExclusive(payload, archiveURL)

        return FileArchiveCreateResult(
            archiveURL: archiveURL,
            affectedDirectory: directory.standardizedFileURL
        )
    }

    static func extractZipArchive(_ archiveURL: URL, into directory: URL) throws -> FileArchiveExtractResult? {
        guard ZipArchiveBrowser.location(for: directory) == nil else {
            throw ZipArchiveBrowserError.unsupportedWrite
        }
        let baseName = (archiveURL.lastPathComponent as NSString).deletingPathExtension
        let destinationName = baseName.isEmpty ? "Archive" : baseName
        let destinationURL = FileConflictResolver.uniqueDestination(for: destinationName, in: directory)
        try ZipArchiveBrowser.extractArchive(archiveURL, to: destinationURL)

        return FileArchiveExtractResult(
            extractedURL: destinationURL,
            affectedDirectory: directory.standardizedFileURL
        )
    }

    static func paste(_ clipboard: FileClipboard, into targetDirectory: URL) throws -> FilePasteResult? {
        guard ZipArchiveBrowser.location(for: targetDirectory) == nil else {
            throw ZipArchiveBrowserError.unsupportedWrite
        }

        var pastedURLs: [URL] = []
        var removedURLs: [URL] = []
        var affectedDirectories = Set<URL>()
        var batchConflictResolution: ConflictResolution?

        for sourceURL in clipboard.urls {
            if ZipArchiveBrowser.canCopyFromArchive(sourceURL) {
                let copiedURLs = try ZipArchiveBrowser.copyVirtualItem(sourceURL, into: targetDirectory)
                pastedURLs.append(contentsOf: copiedURLs)
                affectedDirectories.insert(targetDirectory.standardizedFileURL)
                continue
            }

            // Enter the security scope for the source URL before any
            // file-system operation. This is what makes the call work
            // against FileProvider-backed paths (Dropbox smart-sync,
            // iCloud Drive, OneDrive, etc.): the system materializes
            // the cloud placeholder into a real file on first access
            // and only honors that request inside an active scope.
            // The drop path already does this; paste was missing it,
            // which is why copy → paste failed for Dropbox files even
            // though drag-and-drop succeeded on the same items.
            let scoped = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            let decision = FileConflictResolver.destinationDecision(
                for: sourceURL,
                in: targetDirectory,
                operation: clipboard.operation,
                batchResolution: &batchConflictResolution
            )

            switch decision {
            case .cancel:
                return nil
            case .skip:
                continue
            case let .use(destinationURL, shouldReplace, expectedReplacement):
                try transferItem(
                    from: sourceURL,
                    to: destinationURL,
                    operation: clipboard.operation,
                    replacingExisting: shouldReplace, expectedReplacement: expectedReplacement
                )
                if clipboard.operation == .move {
                    removedURLs.append(sourceURL)
                    affectedDirectories.insert(sourceURL.deletingLastPathComponent().standardizedFileURL)
                }

                pastedURLs.append(destinationURL)
                affectedDirectories.insert(destinationURL.deletingLastPathComponent().standardizedFileURL)
            }
        }

        return FilePasteResult(
            pastedURLs: pastedURLs,
            removedURLs: removedURLs,
            affectedDirectories: affectedDirectories,
            shouldClearClipboard: clipboard.operation == .move
        )
    }

    static func pasteOperationPlan(_ clipboard: FileClipboard, into targetDirectory: URL, progress: Progress? = nil,
                                   onPlannedRequests: (([FileOperationRequest]) -> Void)? = nil) throws -> FilePasteOperationPlan? {
        let targetScoped = targetDirectory.startAccessingSecurityScopedResource()
        defer { if targetScoped { targetDirectory.stopAccessingSecurityScopedResource() } }
        guard ZipArchiveBrowser.location(for: targetDirectory) == nil else {
            throw ZipArchiveBrowserError.unsupportedWrite
        }

        var requests: [FileOperationRequest] = []
        defer { onPlannedRequests?(requests) }
        var affectedDirectories: Set<URL> = [targetDirectory.standardizedFileURL]
        var batchConflictResolution: ConflictResolution?
        var claimedDestinations = Set<String>()

        for sourceURL in clipboard.urls {
            guard progress?.isCancelled != true else { return nil }
            let sourceScoped = sourceURL.startAccessingSecurityScopedResource()
            defer { if sourceScoped { sourceURL.stopAccessingSecurityScopedResource() } }
            if ZipArchiveBrowser.canCopyFromArchive(sourceURL) {
                let destinationURL = FileConflictResolver.uniqueDestination(for: sourceURL.lastPathComponent,
                    in: targetDirectory, excluding: claimedDestinations)
                claimedDestinations.insert(FileConflictResolver.claimKey(destinationURL))
                requests.append(FileOperationRequest(sourceURL: sourceURL, destinationURL: destinationURL,
                                                     shouldReplaceDestination: false))
                continue
            }
            // A stale pasteboard (or a cut whose files another pane
            // already move-pasted) can reference sources that no
            // longer exist. Degrade to skipping them like Finder
            // instead of failing the whole paste. `attributesOfItem`
            // is lstat-based, so a symlink whose target is gone
            // still counts as present and stays copyable.
            guard let expectedSource = SafeFileCopier.currentStamp(sourceURL) else {
                if clipboard.operation == .move {
                    requests.append(FileOperationRequest(sourceURL: sourceURL,
                        destinationURL: targetDirectory.appendingPathComponent(sourceURL.lastPathComponent),
                        shouldReplaceDestination: false, isSkipped: true))
                }
                continue
            }

            let decision = FileConflictResolver.destinationDecision(
                for: sourceURL,
                in: targetDirectory,
                operation: clipboard.operation,
                batchResolution: &batchConflictResolution,
                claimedDestinations: &claimedDestinations
            )

            switch decision {
            case .cancel:
                return nil
            case .skip:
                requests.append(FileOperationRequest(sourceURL: sourceURL,
                    destinationURL: targetDirectory.appendingPathComponent(sourceURL.lastPathComponent),
                    shouldReplaceDestination: false, expectedSource: expectedSource, isSkipped: true))
                continue
            case let .use(destinationURL, shouldReplace, expectedReplacement):
                requests.append(
                    FileOperationRequest(
                        sourceURL: sourceURL,
                        destinationURL: destinationURL,
                        shouldReplaceDestination: shouldReplace, expectedReplacement: expectedReplacement,
                        expectedSource: expectedSource,
                        requestedDestinationURL: targetDirectory.appendingPathComponent(sourceURL.lastPathComponent)
                    )
                )

                if clipboard.operation == .move {
                    affectedDirectories.insert(sourceURL.deletingLastPathComponent().standardizedFileURL)
                }
            }
        }

        guard !requests.isEmpty else { return nil }

        return FilePasteOperationPlan(
            requests: requests,
            affectedDirectories: affectedDirectories,
            shouldClearClipboard: clipboard.operation == .move
        )
    }

    static func drop(_ sourceURL: URL, to targetDirectory: URL, operation: FileClipboard.Operation) throws -> FileDropOperationResult? {
        guard ZipArchiveBrowser.location(for: targetDirectory) == nil else { throw ZipArchiveBrowserError.unsupportedWrite }
        if ZipArchiveBrowser.canCopyFromArchive(sourceURL) {
            guard let copied = try ZipArchiveBrowser.copyVirtualItem(sourceURL, into: targetDirectory).first else { return nil }
            return FileDropOperationResult(destinationURL: copied, removedSourceURL: nil,
                                           affectedDirectories: [targetDirectory.standardizedFileURL])
        }
        let decision = FileConflictResolver.destinationDecision(for: sourceURL, in: targetDirectory, operation: operation)

        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let destinationURL: URL

        switch decision {
        case .cancel, .skip:
            return nil
        case let .use(resolvedDestinationURL, shouldReplace, expectedReplacement):
            destinationURL = resolvedDestinationURL
            try transferItem(
                from: sourceURL,
                to: destinationURL,
                operation: operation,
                replacingExisting: shouldReplace, expectedReplacement: expectedReplacement
            )
        }

        var affectedDirectories: Set<URL> = [targetDirectory.standardizedFileURL]
        if operation == .move {
            affectedDirectories.insert(sourceURL.deletingLastPathComponent().standardizedFileURL)
        }

        return FileDropOperationResult(
            destinationURL: destinationURL,
            removedSourceURL: operation == .move ? sourceURL : nil,
            affectedDirectories: affectedDirectories
        )
    }

    static func urlsShareVolume(_ sourceURL: URL, _ destinationURL: URL) -> Bool {
        var source = stat()
        var parent = stat()
        return lstat(sourceURL.path, &source) == 0
            && stat(destinationURL.deletingLastPathComponent().path, &parent) == 0
            && source.st_dev == parent.st_dev
    }

    static func transferItem(
        from sourceURL: URL,
        to destinationURL: URL,
        operation: FileClipboard.Operation,
        replacingExisting: Bool,
        expectedReplacement: SafeFileCopier.FileStamp? = nil
    ) throws {
        try SafeFileCopier.validateTransfer(from: sourceURL, to: destinationURL, moving: operation == .move)
        let replacement = replacingExisting ? (expectedReplacement ?? SafeFileCopier.currentStamp(destinationURL)) : nil
        let progress = Progress()
        if operation == .copy || !urlsShareVolume(sourceURL, destinationURL) {
            let snapshot = try SafeFileCopier.publishCopy(from: sourceURL, to: destinationURL,
                                                          replacing: replacingExisting, progress: progress,
                                                          requireMoveSafe: operation == .move, expectedReplacement: replacement)
            if operation == .move {
                try SafeFileCopier.removeVerifiedSource(sourceURL, snapshot: snapshot, progress: progress)
            }
            return
        }
        guard replacingExisting else {
            try SafeFileCopier.renameExclusive(sourceURL, destinationURL)
            return
        }

        let staging = try SafeFileCopier.makePrivateDirectory(in: destinationURL.deletingLastPathComponent())
        let payload = staging.appendingPathComponent("payload")
        do {
            try SafeFileCopier.renameExclusive(sourceURL, payload)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        do {
            try SafeFileCopier.publish(payload, to: destinationURL, replacing: true, expectedReplacement: replacement)
        } catch {
            if let recovery = error as? SafeFileCopierError, case .recoveryRequired = recovery { throw recovery }
            do { try SafeFileCopier.renameExclusive(payload, sourceURL) }
            catch { throw SafeFileCopierError.recoveryRequired(payload) }
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        try? FileManager.default.removeItem(at: staging)
    }

    private static func zipArchiveName(for items: [FileItem]) -> String {
        if items.count == 1 {
            let baseName = items[0].url.lastPathComponent
            return baseName.isEmpty ? "Archive.zip" : "\(baseName).zip"
        }

        return "Archive.zip"
    }

    private static func runArchiveCommand(arguments: [String], currentDirectory: URL?) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory

        let errorPipe = Pipe()
        process.standardError = errorPipe

        do {
            try process.run()
        } catch {
            throw FileArchiveOperationError.commandFailed(error.localizedDescription)
        }

        // Drain stderr BEFORE waiting: `ditto` writing more than
        // the ~64 KB kernel pipe buffer of warnings would block
        // forever while we sit in `waitUntilExit()`, deadlocking
        // the operation. `readDataToEndOfFile` returns at EOF,
        // i.e. when the process exits and the write end closes.
        var errorData = Data()
        while let chunk = try errorPipe.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            if errorData.count < 64 * 1024 { errorData.append(chunk.prefix(64 * 1024 - errorData.count)) }
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(data: errorData, encoding: .utf8) ?? ""
            throw FileArchiveOperationError.commandFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

#endif
