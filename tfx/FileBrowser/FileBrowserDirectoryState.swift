#if os(macOS)
import Foundation

struct FileBrowserDirectoryItemsUpdate {
    let allItems: [FileItem]
    let allItemLookup: [FileItem.ID: FileItem]
    let selectedURLs: [URL]
    let shouldRefreshPreview: Bool
}

enum FileBrowserDirectoryState {
    static func itemLookup(for items: [FileItem]) -> [FileItem.ID: FileItem] {
        var lookup: [FileItem.ID: FileItem] = [:]
        lookup.reserveCapacity(items.count)
        for item in items {
            // `item.id` is the already-standardized URL (see
            // `FileItem.standardizedID`), so no re-normalization
            // is required on insert or on subsequent lookups.
            lookup[item.id] = item
        }
        return lookup
    }

    nonisolated static func visibleItemIndexLookup(for items: [FileItem]) -> [FileItem.ID: Int] {
        var lookup: [FileItem.ID: Int] = [:]
        lookup.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            lookup[item.id] = index
        }
        return lookup
    }

    static func selectedItems(from selectedItemIDs: Set<FileItem.ID>, lookup: [FileItem.ID: FileItem]) -> [FileItem] {
        if selectedItemIDs.count <= 1 {
            return selectedItemIDs.compactMap { lookup[$0] }
        }
        // Sort compact keys rather than moving whole FileItems and
        // converting both URLs to paths on each comparison.
        var keys = selectedItemIDs.compactMap { id -> (id: URL, path: String)? in
            guard let item = lookup[id] else { return nil }
            return (id, item.url.path)
        }
        keys.sort { $0.path < $1.path }
        return keys.compactMap { lookup[$0.id] }
    }

    static func selectedVisibleItems(
        selectedItemIDs: Set<FileItem.ID>,
        visibleItems: [FileItem],
        allItemLookup: [FileItem.ID: FileItem],
        visibleItemIndexLookup: [FileItem.ID: Int]
    ) -> [FileItem] {
        // A large selection (including Select All) is faster to collect
        // in display order than to sort every selected row by its index.
        // Keep the index-based path for sparse selections so a single
        // selected file in a large directory doesn't require a full scan.
        if selectedItemIDs.count > visibleItems.count / 2 {
            var result: [FileItem] = []
            result.reserveCapacity(min(selectedItemIDs.count, visibleItems.count))
            for (index, item) in visibleItems.enumerated() {
                guard
                    selectedItemIDs.contains(item.id),
                    visibleItemIndexLookup[item.id] == index,
                    let latestItem = allItemLookup[item.id]
                else { continue }
                result.append(latestItem)
            }
            return result
        }

        return selectedItemIDs
            .compactMap { id -> (index: Int, item: FileItem)? in
                guard
                    let index = visibleItemIndexLookup[id],
                    let item = allItemLookup[id]
                else {
                    return nil
                }

                return (index, item)
            }
            .sorted { $0.index < $1.index }
            .map(\.item)
    }

    static func previewURLs(
        isParentDirectorySelected: Bool,
        selectedItemIDs: Set<FileItem.ID>,
        allItemLookup: [FileItem.ID: FileItem]
    ) -> [URL] {
        if isParentDirectorySelected || selectedItemIDs.isEmpty {
            return []
        }

        func previewURL(for id: URL) -> URL? {
            guard let item = allItemLookup[id] else { return nil }
            // Archive directories are virtual entries and cannot be loaded by
            // PreviewFileInfoLoader. Keep them out of the ordinary preview path.
            if item.isDirectory && item.isArchiveEntry { return nil }
            return item.url
        }
        if selectedItemIDs.count == 1 {
            return selectedItemIDs.compactMap { previewURL(for: $0) }
        }
        var previews = selectedItemIDs.compactMap { id -> (url: URL, path: String)? in
            guard let url = previewURL(for: id) else { return nil }
            return (url, url.path)
        }
        previews.sort { $0.path < $1.path }
        return previews.map(\.url)
    }

    static func applyingCurrentDirectoryChanges(
        allItems: [FileItem],
        currentDirectory: URL,
        adding addedURLs: [URL],
        removing removedURLs: [URL],
        selecting selectionURLs: [URL]
    ) -> FileBrowserDirectoryItemsUpdate {
        let removedIDs = Set(removedURLs.map { $0.standardizedFileURL })
        let addedItems = addedURLs
            .map(\.standardizedFileURL)
            .filter { $0.deletingLastPathComponent().standardizedFileURL == currentDirectory.standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map(FileItem.init)

        var nextItems = allItems
        var shouldRefreshPreview = false

        if !removedIDs.isEmpty {
            nextItems.removeAll { removedIDs.contains($0.id) }
            shouldRefreshPreview = true
        }

        if !addedItems.isEmpty {
            let addedIDs = Set(addedItems.map { $0.id })
            nextItems.removeAll { addedIDs.contains($0.id) }
            nextItems.append(contentsOf: addedItems)
            shouldRefreshPreview = true
        }

        let selectedURLs = selectionURLs
            .map(\.standardizedFileURL)
            .filter { $0.deletingLastPathComponent().standardizedFileURL == currentDirectory.standardizedFileURL }

        return FileBrowserDirectoryItemsUpdate(
            allItems: nextItems,
            allItemLookup: itemLookup(for: nextItems),
            selectedURLs: selectedURLs,
            shouldRefreshPreview: shouldRefreshPreview
        )
    }
}

#endif
