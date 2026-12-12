#if os(macOS)
import Foundation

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
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        let showsHiddenFiles = showHiddenFiles
        let key = sortKey
        let ascending = sortAscending

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let filteredItems = FileBrowserFilterSort.filteredAndSortedItems(
                sourceItems,
                query: query,
                showsHiddenFiles: showsHiddenFiles,
                sortKey: key,
                sortAscending: ascending,
                cancellation: cancellation
            ) else { return }
            let indexes = FileBrowserDirectoryState.visibleItemIndexLookup(for: filteredItems)
            guard !cancellation.isCancelled else { return }

            DispatchQueue.main.async {
                guard
                    let self,
                    self.filterGeneration == generation,
                    !cancellation.isCancelled
                else {
                    return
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
