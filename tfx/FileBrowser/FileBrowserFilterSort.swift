#if os(macOS)
import Foundation

enum FileBrowserFilterSort {
    private enum SortError: Error {
        case cancelled
    }

    nonisolated static func filteredAndSortedItems(
        _ sourceItems: [FileItem],
        query: String,
        showsHiddenFiles: Bool,
        sortKey: FileSortKey,
        sortAscending: Bool,
        cancellation: FilterSortCancellation
    ) -> [FileItem]? {
        let filterStart = PerformanceTrace.now()
        guard !cancellation.isCancelled else { return nil }
        guard var filteredItems = filteredItems(
            sourceItems, query: query, showsHiddenFiles: showsHiddenFiles, cancellation: cancellation
        ) else { return nil }

        // Search results never acquire dimensions. Preserve the selected
        // dimension sort in the model, but show search results by name.
        let searchesWithDimensionSort = !query.isEmpty && sortKey == .dimensions
        let sortKey = searchesWithDimensionSort ? .fastName : sortKey
        let sortAscending = searchesWithDimensionSort || sortAscending

        guard !cancellation.isCancelled else { return nil }
        if filteredItems.count > 1 {
            let dimensionsByID: [FileItem.ID: ImagePixelDimensions]
            if sortKey == .dimensions {
                guard let loadedDimensions = imageDimensionsByID(for: filteredItems, cancellation: cancellation) else {
                    return nil
                }
                dimensionsByID = loadedDimensions
            } else {
                dimensionsByID = [:]
            }

            var comparisonsUntilCheck = 256
            do {
                try filteredItems.sort { lhs, rhs in
                    comparisonsUntilCheck -= 1
                    if comparisonsUntilCheck == 0 {
                        guard !cancellation.isCancelled else { throw SortError.cancelled }
                        comparisonsUntilCheck = 256
                    }
                    return compareForSort(
                        lhs, rhs, sortKey: sortKey, sortAscending: sortAscending,
                        dimensionsByID: dimensionsByID
                    )
                }
            } catch {
                return nil
            }
        }

        guard !cancellation.isCancelled else { return nil }
        PerformanceTrace.log("filter-sort", startedAt: filterStart, detail: "\(sourceItems.count)->\(filteredItems.count) items \(sortKey.rawValue)")
        return filteredItems
    }

    nonisolated static func filteredItems(
        _ sourceItems: [FileItem], query: String, showsHiddenFiles: Bool,
        cancellation: FilterSortCancellation
    ) -> [FileItem]? {
        guard !cancellation.isCancelled else { return nil }
        var filteredItems = sourceItems
        if !showsHiddenFiles || !query.isEmpty {
            filteredItems = []
            // Search results can be much smaller than the directory.
            if query.isEmpty {
                filteredItems.reserveCapacity(sourceItems.count)
            }

            for (index, item) in sourceItems.enumerated() {
                if index.isMultiple(of: 256), cancellation.isCancelled {
                    return nil
                }
                if (showsHiddenFiles || !item.isHidden)
                    && (query.isEmpty || item.searchName.contains(query)) {
                    filteredItems.append(item)
                }
            }
        }
        return cancellation.isCancelled ? nil : filteredItems
    }

    nonisolated private static func compareForSort(
        _ lhs: FileItem,
        _ rhs: FileItem,
        sortKey: FileSortKey,
        sortAscending: Bool,
        dimensionsByID: [FileItem.ID: ImagePixelDimensions]
    ) -> Bool {
        if lhs.isDirectory != rhs.isDirectory {
            return lhs.isDirectory
        }

        let result: ComparisonResult

        switch sortKey {
        case .name:
            result = lhs.name.localizedStandardCompare(rhs.name)
        case .fastName:
            result = comparePlainStrings(lhs.searchName, rhs.searchName)
        case .size:
            result = lhs.size == rhs.size ? .orderedSame : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
        case .dimensions:
            switch (dimensionsByID[lhs.id], dimensionsByID[rhs.id]) {
            case let (lhsDimensions?, rhsDimensions?):
                result = lhsDimensions.compare(to: rhsDimensions)
            case (nil, nil):
                result = .orderedSame
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            }
        case .kind:
            result = comparePlainStrings(lhs.kindSortKey, rhs.kindSortKey)
        case .modified:
            result = compareDates(lhs.modified, rhs.modified)
        case .created:
            result = compareDates(lhs.created, rhs.created)
        }

        if result == .orderedSame, sortKey != .name {
            return comparePlainStrings(lhs.searchName, rhs.searchName) == .orderedAscending
        }

        return sortAscending ? result == .orderedAscending : result == .orderedDescending
    }

    nonisolated private static func imageDimensionsByID(
        for items: [FileItem],
        cancellation: FilterSortCancellation
    ) -> [FileItem.ID: ImagePixelDimensions]? {
        var dimensionsByID: [FileItem.ID: ImagePixelDimensions] = [:]
        for item in items {
            if cancellation.isCancelled { return nil }
            guard let dimensions = FileImageDimensions.listingDimensions(for: item, cancellation: cancellation) else { continue }
            dimensionsByID[item.id] = dimensions
        }

        return cancellation.isCancelled ? nil : dimensionsByID
    }

    nonisolated private static func comparePlainStrings(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if lhs == rhs {
            return .orderedSame
        }

        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    nonisolated private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            if lhs == rhs {
                return .orderedSame
            }
            return lhs < rhs ? .orderedAscending : .orderedDescending
        case (nil, nil):
            return .orderedSame
        case (nil, _):
            return .orderedAscending
        case (_, nil):
            return .orderedDescending
        }
    }
}

#endif
