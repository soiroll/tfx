#if os(macOS)
import Foundation

nonisolated struct DirectoryLoadHeader: Sendable {
    let availableCapacityText: String
    let isArchive: Bool
}

enum FileBrowserDirectoryLoader {
    nonisolated static func load(
        directory: URL,
        chunkSize: Int,
        cancellation: DirectoryLoadCancellation,
        preparedZipListing: ZipDirectoryListing? = nil,
        preparedDirectoryURLs: [URL]? = nil,
        watcherReadiness: DirectoryWatchReadiness? = nil,
        publishHeader: @escaping (Result<DirectoryLoadHeader, Error>) -> Void,
        publishBatch: @escaping ([FileItem], Bool) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let headerStart = PerformanceTrace.now()
            guard !cancellation.isCancelled else { return }
            let archiveLocation = preparedZipListing == nil ? ZipArchiveBrowser.location(for: directory) : nil
            if preparedZipListing != nil || archiveLocation != nil {
                do {
                    let listing: ZipDirectoryListing
                    if let preparedZipListing {
                        listing = preparedZipListing
                    } else {
                        guard let location = archiveLocation else { return }
                        listing = try ZipArchiveBrowser.prepareDirectory(location, cancellation: cancellation)
                    }
                    let entries = listing.entries
                    guard !cancellation.isCancelled else { return }
                    PerformanceTrace.log("zip-directory-header", startedAt: headerStart, detail: directory.path)
                    publishHeader(.success(DirectoryLoadHeader(availableCapacityText: "-", isArchive: true)))

                    let itemsStart = PerformanceTrace.now()
                    var pendingItems: [FileItem] = []
                    pendingItems.reserveCapacity(min(entries.count, chunkSize))

                    for entry in entries {
                        guard !cancellation.isCancelled else { return }

                        pendingItems.append(FileItem(zipEntry: entry, archiveURL: listing.archiveURL))

                        if pendingItems.count >= chunkSize {
                            let batch = pendingItems
                            pendingItems.removeAll(keepingCapacity: true)
                            publishBatch(batch, false)
                        }
                    }

                    publishBatch(pendingItems, true)
                    PerformanceTrace.log("zip-directory-items", startedAt: itemsStart, detail: "\(entries.count) items \(directory.path)")
                } catch {
                    publishHeader(.failure(error))
                }
                return
            }

            watcherReadiness?.markListingStarted()
            let result: Result<DirectoryHeader, Error>
            if let preparedDirectoryURLs {
                result = .success(DirectoryHeader(urls: preparedDirectoryURLs, availableCapacityText: "-"))
            } else {
                result = FileBrowserDirectoryReader.loadHeader(for: directory, cancellation: cancellation)
            }
            PerformanceTrace.log("directory-header", startedAt: headerStart, detail: directory.path)
            guard !cancellation.isCancelled else { return }
            publishHeader(result.map { DirectoryLoadHeader(availableCapacityText: $0.availableCapacityText, isArchive: false) })

            guard case let .success(header) = result else { return }

            let itemsStart = PerformanceTrace.now()
            var pendingItems: [FileItem] = []
            pendingItems.reserveCapacity(min(header.urls.count, chunkSize))

            for url in header.urls {
                guard !cancellation.isCancelled else { return }

                pendingItems.append(FileItem(url: url))

                if pendingItems.count >= chunkSize {
                    let batch = pendingItems
                    pendingItems.removeAll(keepingCapacity: true)
                    publishBatch(batch, false)
                }
            }

            publishBatch(pendingItems, true)
            PerformanceTrace.log("directory-items", startedAt: itemsStart, detail: "\(header.urls.count) items \(directory.path)")
        }
    }
}

#endif
