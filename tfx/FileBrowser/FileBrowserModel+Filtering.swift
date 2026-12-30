#if os(macOS)
import Foundation

/// A completed unfiltered result shares its array and indexes until the source changes.
struct SortedDirectorySnapshot {
    let items: [FileItem]
    let indexes: [FileItem.ID: Int]
    let sortKey: FileSortKey
    let ascending: Bool
    let showsHiddenFiles: Bool

    func matches(sortKey: FileSortKey, ascending: Bool, showsHiddenFiles: Bool) -> Bool {
        self.sortKey == sortKey && self.ascending == ascending
            && self.showsHiddenFiles == showsHiddenFiles
    }
}

extension FileBrowserModel {
    func scheduleFilterAndSort(pruneAfterUpdate: Bool = true) {
        filterWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            self?.applyFiltersAndSortAsync(pruneAfterUpdate: pruneAfterUpdate)
        }
        filterWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
    }

    func applyFiltersAndSortImmediately() {
        applyFiltersAndSortAsync(pruneAfterUpdate: true)
    }

    func applyFiltersAndSortAsync(pruneAfterUpdate: Bool) {
        filterWorkItem?.cancel()
        filterWorkItem = nil
        filterGeneration += 1
        let generation = filterGeneration
        filterSortCancellation?.cancel()
        let cancellation = FilterSortCancellation()
        filterSortCancellation = cancellation
        let sourceItems = allItems
        let sourceRevision = itemSourceRevision
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        let showsHiddenFiles = showHiddenFiles
        let key = effectiveSortKey
        let ascending = effectiveSortAscending
        let snapshot = sortedDirectorySnapshot.flatMap {
            $0.matches(sortKey: key, ascending: ascending, showsHiddenFiles: showsHiddenFiles) ? $0 : nil
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let filteredItems: [FileItem]
            let indexes: [FileItem.ID: Int]
            if let snapshot {
                guard let result = FileBrowserFilterSort.filteredItems(
                    snapshot.items, query: query, showsHiddenFiles: true, cancellation: cancellation
                ) else { return }
                filteredItems = result
                indexes = query.isEmpty ? snapshot.indexes
                    : FileBrowserDirectoryState.visibleItemIndexLookup(for: result)
            } else {
                guard let result = FileBrowserFilterSort.filteredAndSortedItems(
                    sourceItems, query: query, showsHiddenFiles: showsHiddenFiles,
                    sortKey: key, sortAscending: ascending, cancellation: cancellation
                ) else { return }
                filteredItems = result
                indexes = FileBrowserDirectoryState.visibleItemIndexLookup(for: result)
            }
            guard !cancellation.isCancelled else { return }

            DispatchQueue.main.async {
                guard
                    let self,
                    self.filterGeneration == generation,
                    self.itemSourceRevision == sourceRevision,
                    !cancellation.isCancelled
                else {
                    return
                }

                if query.isEmpty && key != .name {
                    self.sortedDirectorySnapshot = SortedDirectorySnapshot(
                        items: filteredItems, indexes: indexes, sortKey: key,
                        ascending: ascending, showsHiddenFiles: showsHiddenFiles
                    )
                }
                self.preparedVisibleIndexes = indexes
                self.items = filteredItems
                self.applyPendingFileSelectionIfVisible()
                if pruneAfterUpdate {
                    self.pruneSelection()
                }
            }
        }
    }
}

#endif
