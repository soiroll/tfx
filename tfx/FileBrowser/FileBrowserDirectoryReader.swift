#if os(macOS)
import Foundation

enum FileBrowserDirectoryReader {
    nonisolated static func loadHeader(for directory: URL, cancellation: DirectoryLoadCancellation? = nil) -> Result<DirectoryHeader, Error> {
        do {
            if let archiveLocation = ZipArchiveBrowser.location(for: directory) {
                let entries = try ZipArchiveBrowser.entries(in: directory)
                let urls = entries.map { ZipArchiveBrowser.virtualURL(archiveURL: archiveLocation.archiveURL, innerPath: $0.path) }
                return .success(DirectoryHeader(urls: urls, availableCapacityText: "-"))
            }

            // Pre-fetch every URL resource key that `FileItem.init` reads,
            // so the per-item `resourceValues(forKeys:)` call inside the
            // loader returns cached values with no extra syscall — critical
            // on network volumes where each missing key would be a round
            // trip. `.volumeAvailableCapacity` is intentionally not fetched
            // here; see the deferred fetch below.
            let urls = try boundedChildren(at: directory, keys: Array(FileItem.resourceKeys),
                                          options: [.skipsPackageDescendants],
                                          isCancelled: { cancellation?.isCancelled == true })
            // Volume capacity is fetched asynchronously through
            // `availableCapacityText(for:)` after the header lands, so a
            // slow `statvfs` on a network share does not block the initial
            // file-list paint.
            return .success(DirectoryHeader(urls: urls, availableCapacityText: "-"))
        } catch {
            return .failure(error)
        }
    }

    nonisolated static let maximumChildren = 100_000

    nonisolated private enum EnumerationError: LocalizedError {
        case tooManyChildren
        var errorDescription: String? {
            String(localized: "Directory contains too many items to display safely.")
        }
    }

    nonisolated static func boundedChildren(
        at directory: URL,
        keys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions,
        isCancelled: () -> Bool = { false },
        limit: Int = maximumChildren
    ) throws -> [URL] {
        var failure: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys,
            options: options.union(.skipsSubdirectoryDescendants),
            errorHandler: { _, error in failure = error; return false }
        ) else { throw CocoaError(.fileReadUnknown) }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            if isCancelled() { throw CancellationError() }
            guard urls.count < limit else { throw EnumerationError.tooManyChildren }
            urls.append(url)
        }
        if let failure { throw failure }
        return urls
    }

    static func availableCapacityText(for directory: URL) -> String {
        if ZipArchiveBrowser.location(for: directory) != nil {
            return "-"
        }

        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])

        if let availableCapacity = values?.volumeAvailableCapacity {
            return FileDisplayTextCache.shared.sizeText(byteCount: Int64(availableCapacity))
        } else {
            return "-"
        }
    }
}

#endif
