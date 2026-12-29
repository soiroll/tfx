#if os(macOS)
import Foundation

extension FileBrowserModel {
    /// Run a copy / move on a background queue with per-byte
    /// progress reporting and a Cancel-safe cleanup pass. The
    /// completion handler runs on the main queue after every
    /// item has been processed (or aborted by Cancel) and
    /// receives the list of URLs that successfully landed at
    /// the destination.
    ///
    /// Per-item failure policy: log to `failures`, continue with
    /// the next item. Cancel policy: stop after the currently
    /// in-flight chunk's enclosing file is rewound and deleted —
    /// the destination directory may still contain successfully
    /// copied earlier items, the source side is left untouched
    /// for any item we didn't finish.
    func runFileOperation(
        kind: FileOperationProgressViewModel.Kind,
        items: [URL],
        destination: URL,
        completion: @escaping (_ added: [URL], _ removedFromSource: [URL]) -> Void
    ) {
        var claimedDestinations = Set<String>()
        let requests = items.map { source in
            let destinationURL = FileConflictResolver.uniqueDestination(
                for: source.lastPathComponent,
                in: destination,
                excluding: claimedDestinations
            )
            claimedDestinations.insert(FileConflictResolver.claimKey(destinationURL))
            return FileOperationRequest(
                sourceURL: source,
                destinationURL: destinationURL,
                shouldReplaceDestination: false,
                requestedDestinationURL: destination.appendingPathComponent(source.lastPathComponent)
            )
        }

        runFileOperation(kind: kind, requests: requests, completion: completion)
    }

    func runFileOperation(
        kind: FileOperationProgressViewModel.Kind,
        requests: [FileOperationRequest],
        preparedOperation: FileOperationProgressViewModel? = nil,
        completion: @escaping (_ added: [URL], _ removedFromSource: [URL]) -> Void
    ) {
        guard preparedOperation != nil || FileOperationRegistry.shared.canAcceptOperation() else {
            show(SafeFileCopierError.operationBusy)
            completion([], [])
            return
        }
        // The byte tally happens on the background queue below —
        // it walks every source tree, which for a 100k-file
        // folder or a slow network volume takes long enough to
        // beachball the main thread. Start with a placeholder
        // total; `Progress` is KVO-safe to update from any
        // thread and the card simply shows a fuller picture once
        // the tally lands.
        let progress = preparedOperation?.progress ?? Progress(totalUnitCount: 1)
        progress.kind = .file
        // `Progress.FileOperationKind` defines `.copying` and
        // `.downloading` but not `.moving`; pick the closest
        // semantic for both kinds. The user-facing label comes
        // from `FileOperationProgressViewModel.kind` anyway.
        progress.fileOperationKind = .copying
        // The current file URL is updated per-item below.
        let viewModel = preparedOperation ?? FileOperationProgressViewModel(kind: kind, progress: progress)
        viewModel.sourceURLs = requests.map(\.sourceURL)
        viewModel.destinationURLs = requests.map(\.destinationURL)
        let originModelID = modelID
        let affectedDirectories = Set(requests.flatMap {
            [$0.sourceURL.deletingLastPathComponent(), $0.destinationURL.deletingLastPathComponent()]
        })
        let shouldRemoveSource = kind == .moving
        if preparedOperation == nil { activeOperations.append(viewModel) }

        FileOperationRegistry.shared.enqueue { [weak self] in
            DispatchQueue.main.async { viewModel.setState(.running) }
            let parentStamps = requests.map { request in
                (SafeFileCopier.currentStamp(request.sourceURL.deletingLastPathComponent()),
                 SafeFileCopier.currentStamp(request.destinationURL.deletingLastPathComponent()))
            }
            var errors: [String] = []
            var hasUnknownState = false
            var unknownSources = Set<URL>()
            var itemErrors: [URL: String] = [:]
            // Pre-flight: tally per-request byte sizes so the
            // progress bar reflects actual work rather than item
            // count, and so the same-volume move fast path can
            // credit its bytes without re-walking the tree.
            var zipDeadline: ContinuousClock.Instant?
            var requestSizes: [Int64] = []
            var cancelledDuringPreflight = false
            for request in requests {
                if progress.isCancelled { break }
                if request.isSkipped { requestSizes.append(0); continue }
                let source = request.sourceURL
                let scoped = source.startAccessingSecurityScopedResource()
                defer {
                    if scoped {
                        source.stopAccessingSecurityScopedResource()
                    }
                }
                if ZipArchiveBrowser.canCopyFromArchive(source) {
                    if zipDeadline == nil {
                        zipDeadline = ContinuousClock.now.advanced(by: .seconds(60))
                    }
                    do {
                        requestSizes.append(try ZipArchiveBrowser.totalSize(of: source, progress: progress, deadline: zipDeadline))
                    } catch SafeFileCopierError.cancelled {
                        cancelledDuringPreflight = true
                        break
                    } catch {
                        // Keep the runner's per-item failure policy. The copy
                        // phase will report the archive error for this item.
                        requestSizes.append(0)
                    }
                } else {
                    requestSizes.append(SafeFileCopier.totalSize(of: source, progress: progress))
                }
            }
            if cancelledDuringPreflight || progress.isCancelled {
                let logError = shouldRemoveSource ? FileOperationLog.write(kind: "move", items: requests.map {
                    .init(source: $0.sourceURL.path, requestedDestination: $0.requestedDestinationURL.path,
                          actualDestination: nil, conflict: $0.shouldReplaceDestination ? "replace" : ($0.requestedDestinationURL == $0.destinationURL ? "none" : "rename"), result: "cancelled")
                }, result: "cancelled") : nil
                DispatchQueue.main.async { [weak self] in
                    viewModel.setItemResults(requests.map {
                        FileOperationItemResult(sourceURL: $0.sourceURL, destinationURL: $0.destinationURL,
                            outcome: .notMoved, message: nil)
                    })
                    if let logError { self?.showFileOperationLogError(logError) }
                    viewModel.finish(state: .cancelled, errors: [])
                    FileOperationRegistry.shared.unregister(viewModel)
                    self?.activeOperations.removeAll { $0 === viewModel }
                    completion([], [])
                }
                return
            }
            progress.totalUnitCount = max(requestSizes.reduce(0) { total, size in
                let (sum, overflow) = total.addingReportingOverflow(size)
                return overflow ? .max : sum
            }, 1)

            var added: [URL] = []
            var removed: [URL] = []
            var remainingZipBudget = ZipArchiveReader.maxExtractedBytes
            let sharedZipDeadline = zipDeadline ?? ContinuousClock.now.advanced(by: .seconds(60))

            for (requestIndex, request) in requests.enumerated() {
                if progress.isCancelled { break }
                if request.isSkipped { continue }
                let source = request.sourceURL
                let destURL = request.destinationURL
                progress.fileURL = source

                do {
                    let scoped = source.startAccessingSecurityScopedResource()
                    let destinationDirectory = destURL.deletingLastPathComponent()
                    let destinationScoped = destinationDirectory.startAccessingSecurityScopedResource()
                    defer {
                        if destinationScoped {
                            destinationDirectory.stopAccessingSecurityScopedResource()
                        }
                        if scoped {
                            source.stopAccessingSecurityScopedResource()
                        }
                    }

                    if ZipArchiveBrowser.canCopyFromArchive(source) {
                        let copied = try ZipArchiveBrowser.copyVirtualItem(source, to: destURL, progress: progress,
                                                                            remainingBudget: &remainingZipBudget,
                                                                            deadline: sharedZipDeadline)
                        added.append(copied)
                        continue
                    }

                    try SafeFileCopier.validateSource(source, expected: request.expectedSource)

                    // Same-volume moves go through `moveItem` — an
                    // atomic rename that keeps metadata.
                    // Cross-volume moves verify both trees before removing the original.
                    if shouldRemoveSource,
                       FileBrowserFileOperations.urlsShareVolume(source, destURL) {
                        try SafeFileCopier.withMutationLock {
                            try SafeFileCopier.validateSource(source, expected: request.expectedSource)
                            try FileBrowserFileOperations.transferItem(
                                from: source,
                                to: destURL,
                                operation: .move,
                                replacingExisting: request.shouldReplaceDestination, expectedReplacement: request.expectedReplacement
                            )
                        }
                        progress.completedUnitCount += requestSizes[requestIndex]
                        added.append(destURL)
                        removed.append(source)
                        continue
                    }

                    let snapshot = try SafeFileCopier.publishCopy(
                        from: source, to: destURL,
                        replacing: request.shouldReplaceDestination, progress: progress, requireMoveSafe: shouldRemoveSource,
                        expectedReplacement: request.expectedReplacement, expectedSource: request.expectedSource
                    )
                    added.append(destURL)
                    if shouldRemoveSource {
                        // Source-side cleanup only after the
                        // destination is fully written and
                        // verified by `copy(...)` returning
                        // without throwing. This preserves the
                        // copy-verify-delete invariant.
                        try SafeFileCopier.removeVerifiedSource(source, snapshot: snapshot, progress: progress)
                        removed.append(source)
                    }
                } catch SafeFileCopierError.cancelled {
                    break
                } catch {
                    itemErrors[source] = error.localizedDescription
                    errors.append("\(source.path) → \(destURL.path): \(error.localizedDescription)")
                    if let failure = error as? SafeFileCopierError, case .recoveryRequired = failure {
                        hasUnknownState = true
                        unknownSources.insert(source)
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.show(error)
                    }
                }
            }
            let itemResults = requests.map { request in
                let outcome: FileOperationItemResult.Outcome
                if unknownSources.contains(request.sourceURL) { outcome = .unknown }
                else if removed.contains(request.sourceURL) { outcome = .moved }
                else if added.contains(request.destinationURL) { outcome = .copied }
                else { outcome = .notMoved }
                return FileOperationItemResult(sourceURL: request.sourceURL, destinationURL: request.destinationURL,
                    outcome: outcome, message: itemErrors[request.sourceURL])
            }
            let operationResult: String
            if hasUnknownState { operationResult = "unknown" }
            else if !added.isEmpty && (!errors.isEmpty || progress.isCancelled || requests.contains(where: \.isSkipped)) { operationResult = "partialSuccess" }
            else if !errors.isEmpty { operationResult = "failed" }
            else if progress.isCancelled { operationResult = "cancelled" }
            else if requests.allSatisfy(\.isSkipped) { operationResult = "skipped" }
            else { operationResult = "completed" }
            let receipts = requests.enumerated().compactMap { index, request -> FileOperationHistory.Receipt? in
                guard removed.contains(request.sourceURL), !request.shouldReplaceDestination else { return nil }
                return FileOperationHistory.receipt(source: request.sourceURL, destination: request.destinationURL,
                    before: request.expectedSource, sourceParent: parentStamps[index].0, destinationParent: parentStamps[index].1)
            }
            if !added.isEmpty || hasUnknownState {
                FileOperationHistory.shared.record(receipts, eligible: shouldRemoveSource && !hasUnknownState && receipts.count == added.count)
            }
            let logError = shouldRemoveSource ? FileOperationLog.write(kind: "move", items: requests.map { request in
                let result: String
                if request.isSkipped { result = "skipped" }
                else if unknownSources.contains(request.sourceURL) { result = "unknown" }
                else if removed.contains(request.sourceURL) { result = "moved" }
                else if added.contains(request.destinationURL) { result = "copied" }
                else if itemErrors[request.sourceURL] != nil { result = "failed" }
                else { result = progress.isCancelled ? "cancelled" : "skipped" }
                return .init(source: request.sourceURL.path, requestedDestination: request.requestedDestinationURL.path,
                    actualDestination: !request.isSkipped && added.contains(request.destinationURL) ? request.destinationURL.path : nil,
                    conflict: request.isSkipped ? "skip" : (request.shouldReplaceDestination ? "replace" : (request.requestedDestinationURL == request.destinationURL ? "none" : "rename")), result: result)
            }, result: operationResult) : nil
            let finalErrors = errors
            let unknown = hasUnknownState
            let completedAdded = added
            let completedRemoved = removed

            DispatchQueue.main.async { [weak self] in
                // Remove only this operation's card — another
                // operation started meanwhile keeps its own.
                let state: FileOperationProgressViewModel.State
                if unknown { state = .unknown }
                else if !completedAdded.isEmpty && (!finalErrors.isEmpty || progress.isCancelled || requests.contains(where: \.isSkipped)) { state = .partialSuccess }
                else if !finalErrors.isEmpty { state = .failed }
                else if progress.isCancelled { state = .cancelled }
                else { state = .completed }
                FileOperationNotifier.notifyDirectoriesChanged(Array(affectedDirectories),
                    removedURLs: completedRemoved, originModelID: originModelID)
                if let logError { self?.showFileOperationLogError(logError) }
                viewModel.setItemResults(itemResults)
                viewModel.finish(state: state, errors: finalErrors)
                FileOperationRegistry.shared.unregister(viewModel)
                self?.activeOperations.removeAll { $0 === viewModel }
                completion(completedAdded, completedRemoved)
            }
        }
    }
}

#endif
