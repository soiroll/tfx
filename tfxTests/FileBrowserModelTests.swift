#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import tfx

/// Focused tests for `FileBrowserModel` mutators.
///
/// Navigation tests await validation commits. Directory reload completion is
/// awaited only where a test asserts listing behavior. The
/// model's reload work happens on background queues and finishes after the
/// test if it hasn't already — the model is `[weak self]` driven, so a torn
/// down model simply drops in-flight work.
@Suite("FileBrowserModel")
@MainActor
struct FileBrowserModelTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tfx-model-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitForNavigation(_ model: FileBrowserModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.navigationCancellation != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.navigationCancellation == nil)
    }

    private nonisolated static func waitForSignal(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 5) == .success
    }

    @Test
    func commandClickDefersDeselectionUntilMouseUp() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileBrowserModel(initialDirectory: dir)
        let a = FileItem(url: dir.appendingPathComponent("a.txt"))
        let b = FileItem(url: dir.appendingPathComponent("b.txt"))
        model.items = [a, b]
        model.allItems = [a, b]
        model.allItemLookup = [a.id: a, b.id: b]
        model.select(a)
        model.select(b, extending: true)
        model.selectForMouseDown(a, modifiers: .command)
        #expect(model.selectedItemIDs == [a.id, b.id])
        #expect(Set(model.dragItemsForFileRow(a).map(\.url)) == [a.url, b.url])
        model.selectForMouseUp(a, modifiers: .command)
        #expect(model.selectedItemIDs == [b.id])
    }

    @Test
    func sourceMutationInvalidatesSortedSnapshotEvenAtSameCount() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileBrowserModel(initialDirectory: dir)
        let a = FileItem(url: dir.appendingPathComponent("a.txt"))
        let b = FileItem(url: dir.appendingPathComponent("b.txt"))
        model.allItems = [a]
        model.sortedDirectorySnapshot = SortedDirectorySnapshot(
            items: [a], indexes: [a.id: 0], sortKey: .fastName,
            ascending: true, showsHiddenFiles: false
        )
        let revision = model.itemSourceRevision
        model.allItems = [b]
        #expect(model.sortedDirectorySnapshot == nil)
        #expect(model.itemSourceRevision == revision + 1)
        model.allItems.append(a)
        #expect(model.itemSourceRevision == revision + 2)
    }

    @Test
    func searchAndClearRestoreSortedItemsAndVisibleIndexes() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.txt").standardizedFileURL
        let b = dir.appendingPathComponent("b.txt").standardizedFileURL
        try Data().write(to: a)
        try Data().write(to: b)
        let model = FileBrowserModel(initialDirectory: dir)

        func waitForItems(_ expected: [URL]) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while model.items.map(\.id) != expected, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.items.map(\.id) == expected)
            #expect(model.visibleItemIndexLookup == Dictionary(uniqueKeysWithValues:
                expected.enumerated().map { ($0.element, $0.offset) }))
        }

        try await waitForItems([a, b])
        #expect(model.sortedDirectorySnapshot != nil)
        model.searchText = "b.txt"
        try await waitForItems([b])
        model.searchText = ""
        try await waitForItems([a, b])
    }

    @Test
    func dimensionsColumnVisibilityAndSearchControlSort() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileBrowserModel(initialDirectory: dir)
        model.setFileListVisible(true)
        model.sortKey = .dimensions
        model.sortAscending = false
        #expect(model.allowsImageDimensions)
        #expect(model.effectiveSortKey == .dimensions)
        let pendingSort = try #require(model.filterSortCancellation)

        model.searchText = "image"
        #expect(pendingSort.isCancelled)
        #expect(!model.allowsImageDimensions)
        #expect(model.effectiveSortKey == .fastName)
        #expect(model.effectiveSortAscending)

        model.searchText = ""
        #expect(model.allowsImageDimensions)
        #expect(model.effectiveSortKey == .dimensions)
        #expect(!model.effectiveSortAscending)

        model.setDimensionsColumnVisible(false)
        #expect(!model.allowsImageDimensions)
        #expect(model.sortKey == .fastName)
        #expect(model.sortAscending)
        model.setDimensionsColumnVisible(true)
        model.setFileListVisible(false)
        #expect(!model.allowsImageDimensions)
    }

    @Test
    func initialStateReflectsInitialDirectory() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = FileBrowserModel(initialDirectory: dir)
        #expect(model.currentDirectory == dir.standardizedFileURL)
        #expect(!model.canGoBack)
        #expect(!model.canGoForward)
        #expect(model.selectedItemIDs.isEmpty)
        #expect(model.primarySelectedItemID == nil)
        #expect(!model.isParentDirectorySelected)
    }

    @Test
    func preparedIndexesApplyOnlyToTheirSortedSnapshot() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileBrowserModel(initialDirectory: dir)
        let a = FileItem(url: dir.appendingPathComponent("a.txt"))
        let b = FileItem(url: dir.appendingPathComponent("b.txt"))
        model.preparedVisibleIndexes = FileBrowserDirectoryState.visibleItemIndexLookup(for: [b, a])
        model.items = [b, a]
        #expect(model.preparedVisibleIndexes == nil)
        #expect(model.visibleItemIndexLookup == [b.id: 0, a.id: 1])

        model.items = [a]
        model.pendingVisibleIndexAppendStart = 1
        model.items.append(b)
        #expect(model.visibleItemIndexLookup == [a.id: 0, b.id: 1])
    }

    @Test
    func pendingSelectionGetsPreviewWhenItsBatchArrives() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileBrowserModel(initialDirectory: dir)
        let selected = FileItem(url: dir.appendingPathComponent("selected.txt"))
        let other = FileItem(url: dir.appendingPathComponent("other.txt"))
        model.select(selected)
        model.indexLoadedItems([other])
        #expect(model.previewURLs.isEmpty)
        model.indexLoadedItems([selected])
        #expect(model.previewURLs == [selected.url])
        #expect(model.allItemLookup.count == 2)
    }

    @Test
    func directoryPreviewTypeFollowsSelection() throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folderURL = root.appendingPathComponent("docs.md", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
        let folder = FileItem(url: folderURL)
        let file = FileItem(url: root.appendingPathComponent("notes.md"))
        let model = FileBrowserModel(initialDirectory: root)
        model.indexLoadedItems([folder, file])

        model.select(folder)
        #expect(model.previewURLs == [folder.url])
        #expect(model.previewDirectoryURLs == [folder.id])

        model.select(file)
        #expect(model.previewURLs == [file.url])
        #expect(model.previewDirectoryURLs.isEmpty)
    }

    @Test
    func navigateRecordsHistory() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigate(to: dirB)
        try await waitForNavigation(model)
        #expect(model.currentDirectory == dirB.standardizedFileURL)
        #expect(model.canGoBack)
        #expect(!model.canGoForward)
    }

    @Test
    func typeAheadSelectsByAccumulatedPrefix() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let names = ["apple.txt", "banana.txt", "chart.txt", "charlie.txt"]
        for name in names {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
        let model = FileBrowserModel(initialDirectory: dir)
        let items = names.map { FileItem(url: dir.appendingPathComponent($0)) }
        model.items = items

        model.selectByTypeAhead("C")
        #expect(model.primarySelectedItemID == items[2].id)

        for key in ["h", "a", "r"] {
            model.selectByTypeAhead(key)
        }
        #expect(model.primarySelectedItemID == items[2].id)

        model.selectByTypeAhead("l")
        #expect(model.primarySelectedItemID == items[3].id)

        // No item starts with "charlz" — selection AND prefix stay at
        // the last hit, so continuing with a valid extension works.
        model.selectByTypeAhead("z")
        #expect(model.primarySelectedItemID == items[3].id)
        model.selectByTypeAhead("i")
        #expect(model.primarySelectedItemID == items[3].id)

        // After the reset interval the next keystroke starts fresh.
        model.typeSelectLastKeystrokeAt = Date(timeIntervalSinceNow: -5)
        model.selectByTypeAhead("a")
        #expect(model.primarySelectedItemID == items[0].id)
        // The status line mirrors the active prefix.
        #expect(model.typeSelectDisplay == "a")
    }

    @Test
    func typeAheadRepeatedKeyCyclesPastFolders() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Listing order mirrors the pane sort: folders first, then
        // files. A repeated "c" must walk folder → files → wrap.
        let folderURL = dir.appendingPathComponent("chapters", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        for name in ["chart.txt", "charlie.txt"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }

        let model = FileBrowserModel(initialDirectory: dir)
        let items = [
            FileItem(url: folderURL),
            FileItem(url: dir.appendingPathComponent("chart.txt")),
            FileItem(url: dir.appendingPathComponent("charlie.txt"))
        ]
        model.items = items

        model.selectByTypeAhead("c")
        #expect(model.primarySelectedItemID == items[0].id)

        model.selectByTypeAhead("c")
        #expect(model.primarySelectedItemID == items[1].id)

        model.selectByTypeAhead("c")
        #expect(model.primarySelectedItemID == items[2].id)

        // Past the last match the cycle wraps to the first one.
        model.selectByTypeAhead("c")
        #expect(model.primarySelectedItemID == items[0].id)

        // Cycling keeps the single-character buffer, so a different
        // key still extends the prefix from it: "c" + "harl" ...
        model.selectByTypeAhead("h")
        model.selectByTypeAhead("a")
        model.selectByTypeAhead("r")
        model.selectByTypeAhead("l")
        #expect(model.primarySelectedItemID == items[2].id)
    }

    @Test
    func navigationCollapsesFoldersOutsideTargetPath() async throws {
        let base = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let dirA = base.appendingPathComponent("a", isDirectory: true)
        let dirAB = dirA.appendingPathComponent("b", isDirectory: true)
        let dirX = base.appendingPathComponent("x", isDirectory: true)
        let dirXY = dirX.appendingPathComponent("y", isDirectory: true)
        for dir in [dirAB, dirXY] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let model = FileBrowserModel(initialDirectory: base)
        model.markFolderExpanded(dirA)
        model.markFolderExpanded(dirAB)
        model.markFolderExpanded(dirX)

        model.navigate(to: dirXY)
        try await waitForNavigation(model)

        // Only the path to the new listing stays open; the subtree the
        // user had open under `a` folds away.
        #expect(model.isFolderExpanded(dirX))
        #expect(model.isFolderExpanded(dirXY))
        #expect(!model.isFolderExpanded(dirA))
        #expect(!model.isFolderExpanded(dirAB))
    }

    @Test
    func goBackRestoresPreviousDirectory() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigate(to: dirB)
        try await waitForNavigation(model)
        model.goBack()
        try await waitForNavigation(model)
        #expect(model.currentDirectory == dirA.standardizedFileURL)
        #expect(!model.canGoBack)
        #expect(model.canGoForward)
    }

    @Test
    func goForwardReturnsToLaterDirectory() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigate(to: dirB)
        try await waitForNavigation(model)
        model.goBack()
        try await waitForNavigation(model)
        model.goForward()
        try await waitForNavigation(model)
        #expect(model.currentDirectory == dirB.standardizedFileURL)
        #expect(model.canGoBack)
        #expect(!model.canGoForward)
    }

    @Test
    func newNavigationClearsForwardStack() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        let dirC = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: dirC)
        }

        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigate(to: dirB)
        try await waitForNavigation(model)
        model.goBack()
        try await waitForNavigation(model)
        #expect(model.canGoForward)
        model.navigate(to: dirC)
        try await waitForNavigation(model)
        #expect(!model.canGoForward)
    }

    @Test
    func clearSelectionResetsAllSelectionState() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = FileBrowserModel(initialDirectory: dir)
        let dummy = dir.appendingPathComponent("dummy").standardizedFileURL
        model.selectedItemIDs = [dummy]
        model.primarySelectedItemID = dummy
        model.selectionAnchorItemID = dummy
        model.isParentDirectorySelected = true

        model.clearSelection()

        #expect(model.selectedItemIDs.isEmpty)
        #expect(model.primarySelectedItemID == nil)
        #expect(model.selectionAnchorItemID == nil)
        #expect(!model.isParentDirectorySelected)
    }

    @Test
    func inlineRenameRenamesSelectedItem() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("old.txt")
        let destination = dir.appendingPathComponent("renamed.txt").standardizedFileURL
        FileManager.default.createFile(atPath: source.path, contents: Data())

        let model = FileBrowserModel(initialDirectory: dir)
        model.updateCurrentDirectoryItems(
            adding: [source],
            selecting: [source],
            pruneAfterUpdate: false
        )

        model.renameSelectedItem()
        #expect(model.inlineNameEdit?.text == "old.txt")

        model.setInlineNameEditText("renamed.txt")
        model.commitInlineNameEdit()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.primarySelectedItemID != destination, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(model.inlineNameEdit == nil)
        #expect(model.primarySelectedItemID == destination)
    }

    @Test
    func cancelInlineNewFileKeepsCreatedPlaceholder() throws {
        // Behaviour changed in 0.7.94: cancelling the inline rename for a
        // freshly-created file no longer deletes the file on disk — the
        // placeholder name (e.g. "untitled") is committed instead. The
        // user explicitly asked for this so partial work is never lost
        // when they tab away or click elsewhere mid-edit.
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = FileBrowserModel(initialDirectory: dir)
        model.createFile()

        let createdURL = try #require(model.inlineNameEdit?.url)
        #expect(FileManager.default.fileExists(atPath: createdURL.path))

        model.cancelInlineNameEdit()

        #expect(FileManager.default.fileExists(atPath: createdURL.path))
        #expect(model.inlineNameEdit == nil)
    }

    @Test
    func navigateClearsSelection() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let model = FileBrowserModel(initialDirectory: dirA)
        let dummy = dirA.appendingPathComponent("dummy").standardizedFileURL
        model.selectedItemIDs = [dummy]
        model.primarySelectedItemID = dummy

        model.navigate(to: dirB)
        try await waitForNavigation(model)

        #expect(model.selectedItemIDs.isEmpty)
        #expect(model.primarySelectedItemID == nil)
    }

    @Test
    func navigateToSameDirectoryIsNoOp() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = FileBrowserModel(initialDirectory: dir)
        model.navigate(to: dir)
        try await waitForNavigation(model)
        // No history is recorded since the destination matches current.
        #expect(!model.canGoBack)
    }
    @Test(arguments: [false, true], [false, true])
    func newerNavigationDiscardsBlockedResult(oldFails: Bool, returnsToCurrent: Bool) async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        let dirC = try Self.makeTempDir()
        defer {
            for directory in [dirA, dirB, dirC] { try? FileManager.default.removeItem(at: directory) }
        }
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigationValidator = { url, _ in
            if url == dirB {
                started.signal()
                release.wait()
                defer { finished.signal() }
                if oldFails { throw CocoaError(.fileReadNoSuchFile) }
                return FileBrowserNavigationDestination(url: url.standardizedFileURL, isArchive: false)
            }
            return try FileBrowserNavigationDestination.validate(url)
        }
        model.navigate(to: dirB)
        let didStart = await Task.detached { Self.waitForSignal(started) }.value
        #expect(didStart)
        #expect(model.currentDirectory == dirA.standardizedFileURL)
        #expect(!model.canGoBack)
        let latest = returnsToCurrent ? dirA : dirC
        model.navigate(to: latest)
        try await waitForNavigation(model)
        #expect(model.currentDirectory == latest.standardizedFileURL)
        release.signal()
        let didFinish = await Task.detached { Self.waitForSignal(finished) }.value
        #expect(didFinish)
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.currentDirectory == latest.standardizedFileURL)
        #expect(!model.isShowingError)
        #expect(model.canGoBack == !returnsToCurrent)
        if !returnsToCurrent {
            model.goBack()
            try await waitForNavigation(model)
            #expect(model.currentDirectory == dirA.standardizedFileURL)
        }
    }

    @Test
    func failedBackPreservesDirectoryAndHistory() async throws {
        let dirA = try Self.makeTempDir()
        let dirB = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        let model = FileBrowserModel(initialDirectory: dirA)
        model.navigate(to: dirB)
        try await waitForNavigation(model)
        try FileManager.default.removeItem(at: dirA)
        model.goBack()
        try await waitForNavigation(model)
        #expect(model.currentDirectory == dirB.standardizedFileURL)
        #expect(model.canGoBack)
        #expect(!model.canGoForward)
        #expect(model.isShowingError)
    }

    @Test
    func invalidDestinationKeepsListingAndSelection() async throws {
        let directory = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("file.txt").standardizedFileURL
        try Data().write(to: file)
        let model = FileBrowserModel(initialDirectory: directory)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.items.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let item = try #require(model.items.first)
        model.select(item)
        model.navigate(to: file)
        try await waitForNavigation(model)
        #expect(model.currentDirectory == directory.standardizedFileURL)
        #expect(model.items.map(\.id) == [file])
        #expect(model.primarySelectedItemID == file)
        #expect(!model.canGoBack)
        #expect(model.isShowingError)
    }

    @Test
    func sameDirectoryRunsTabCommitWithoutHistory() async throws {
        let directory = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = FileBrowserModel(initialDirectory: directory)
        var committed = false
        var succeeded = false
        model.navigate(to: directory, recordsHistory: false, beforeCommit: {
            committed = true
            return true
        }, onSuccess: { succeeded = true })
        try await waitForNavigation(model)
        #expect(committed)
        #expect(succeeded)
        #expect(!model.canGoBack)
    }

    @Test
    func committedNavigationKeepsPathWhenListingFails() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("removed-after-validation").standardizedFileURL
        let model = FileBrowserModel(initialDirectory: dir)
        model.navigationValidator = { _, _ in
            FileBrowserNavigationDestination(url: target, isArchive: false)
        }
        model.navigate(to: target)
        try await waitForNavigation(model)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !model.isShowingError, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.currentDirectory == target)
        #expect(model.canGoBack)
        #expect(model.isShowingError)
    }

    @Test
    func swapCommitsBothDirectoriesOnlyAfterBothValidate() async throws {
        let a = try Self.makeTempDir()
        let b = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: a)
            try? FileManager.default.removeItem(at: b)
        }
        let left = FileBrowserModel(initialDirectory: a)
        let right = FileBrowserModel(initialDirectory: b)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        right.navigationValidator = { url, token in
            started.signal()
            release.wait()
            return try FileBrowserNavigationDestination.validate(url, cancellation: token)
        }
        left.swapDirectories(with: right)
        #expect(await Task.detached { Self.waitForSignal(started) }.value)
        try await Task.sleep(for: .milliseconds(30))
        #expect(left.currentDirectory == a.standardizedFileURL)
        #expect(right.currentDirectory == b.standardizedFileURL)
        release.signal()
        try await waitForNavigation(left)
        try await waitForNavigation(right)
        #expect(left.currentDirectory == b.standardizedFileURL)
        #expect(right.currentDirectory == a.standardizedFileURL)
        #expect(left.canGoBack && right.canGoBack)
    }

    @Test(arguments: [false, true])
    func swapFailureOrSupersessionKeepsBothOriginalDirectories(supersede: Bool) async throws {
        let a = try Self.makeTempDir()
        let b = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: a)
            try? FileManager.default.removeItem(at: b)
        }
        let left = FileBrowserModel(initialDirectory: a)
        let right = FileBrowserModel(initialDirectory: b)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        right.navigationValidator = { _, _ in
            started.signal()
            release.wait()
            throw CocoaError(.fileReadNoSuchFile)
        }
        left.swapDirectories(with: right)
        #expect(await Task.detached { Self.waitForSignal(started) }.value)
        try await Task.sleep(for: .milliseconds(30))
        if supersede { left.navigate(to: a) }
        release.signal()
        try await waitForNavigation(left)
        try await waitForNavigation(right)
        #expect(left.currentDirectory == a.standardizedFileURL)
        #expect(right.currentDirectory == b.standardizedFileURL)
        #expect(!left.canGoBack && !right.canGoBack)
        #expect(right.isShowingError == !supersede)
    }

    @Test
    func navigationExecutorCoalescesPendingWorkAndKeepsCancelledSlotsOccupied() async throws {
        let executor = NavigationValidationExecutor()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); release.signal() }
        let first = DirectoryLoadCancellation()
        let second = DirectoryLoadCancellation()
        for token in [first, second] {
            executor.submit(cancellation: token, work: {
                started.signal()
                release.wait()
                return FileBrowserNavigationDestination(url: URL(filePath: "/"), isArchive: false)
            }, completion: { _ in })
        }
        #expect(await Task.detached { Self.waitForSignal(started) && Self.waitForSignal(started) }.value)
        first.cancel()
        second.cancel()
        var oldCompleted = false
        var latestCompleted = false
        executor.submit(cancellation: DirectoryLoadCancellation(), work: {
            FileBrowserNavigationDestination(url: URL(filePath: "/old"), isArchive: false)
        }, completion: { _ in oldCompleted = true })
        executor.submit(cancellation: DirectoryLoadCancellation(), work: {
            FileBrowserNavigationDestination(url: URL(filePath: "/latest"), isArchive: false)
        }, completion: { _ in latestCompleted = true })
        try await Task.sleep(for: .milliseconds(30))
        #expect(!oldCompleted && !latestCompleted)
        release.signal()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !latestCompleted, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(latestCompleted && !oldCompleted)
    }

    @Test
    func noHistoryNavigationCommandsPreservePendingIntent() async throws {
        let root = URL(filePath: "/")
        let target = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: target) }
        let model = FileBrowserModel(initialDirectory: root)
        model.navigate(to: target, pendingTabID: UUID())
        let token = model.navigationCancellation
        let pendingID = model.pendingNavigationTabID
        model.goUp()
        model.goBack()
        model.goForward()
        #expect(model.navigationCancellation === token)
        #expect(model.pendingNavigationTabID == pendingID)
        try await waitForNavigation(model)
        #expect(model.currentDirectory == target.standardizedFileURL)
        #expect(model.pendingNavigationTabID == nil)
    }

    @Test
    func timedOutQueuedNavigationDoesNotReleaseBlockedSlotsOrCommitLater() async throws {
        let directory = try Self.makeTempDir()
        let later = try Self.makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: later)
        }
        let model = FileBrowserModel(initialDirectory: directory)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal(); release.signal() }
        let blocked = directory.appendingPathComponent("blocked")
        model.navigationValidator = { url, token in
            if url == blocked {
                started.signal()
                release.wait()
            }
            return try FileBrowserNavigationDestination.validate(url, cancellation: token)
        }
        model.navigate(to: blocked)
        let firstStarted = await Task.detached { Self.waitForSignal(started) }.value
        try #require(firstStarted)
        model.navigate(to: blocked)
        let secondStarted = await Task.detached { Self.waitForSignal(started) }.value
        try #require(secondStarted)

        model.navigationTimeout = 0.1
        let pendingID = UUID()
        model.navigate(to: later, pendingTabID: pendingID)
        let expired = try #require(model.navigationCancellation)
        #expect(model.pendingNavigationTabID == pendingID)
        try await waitForNavigation(model)
        #expect(expired.isCancelled)
        #expect(model.pendingNavigationTabID == nil)
        #expect(model.isShowingError)
        #expect(model.currentDirectory == directory.standardizedFileURL)
        #expect(!model.canGoBack)

        model.navigationTimeout = 5
        model.navigate(to: later)
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.navigationCancellation != nil)
        #expect(model.currentDirectory == directory.standardizedFileURL)
        release.signal()
        try await waitForNavigation(model)
        #expect(model.currentDirectory == later.standardizedFileURL)
        #expect(model.canGoBack)
    }

    @Test
    func typedDirectoryWithoutTrailingSlashDoesNotAddHistory() async throws {
        let directory = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = FileBrowserModel(initialDirectory: directory)
        model.navigate(to: URL(filePath: directory.path, directoryHint: .inferFromPath))
        try await waitForNavigation(model)
        #expect(model.currentDirectory == directory.standardizedFileURL)
        #expect(!model.canGoBack)
    }

    @Test
    func adjacentTabUsesPendingIDEvenWhenTabsShareDirectory() {
        let directory = URL(filePath: "/tmp", directoryHint: .isDirectory)
        let tabs = [FilePaneTab(directory: directory), FilePaneTab(directory: directory), FilePaneTab(directory: directory)]
        let first = FilePaneTab.adjacent(in: tabs, activeID: tabs[0].id, pendingID: nil, delta: 1)
        #expect(first?.id == tabs[1].id)
        #expect(FilePaneTab.adjacent(in: tabs, activeID: tabs[0].id, pendingID: first?.id, delta: 1)?.id == tabs[2].id)
        #expect(FilePaneTab.adjacent(in: tabs, activeID: tabs[0].id, pendingID: first?.id, delta: -1)?.id == tabs[0].id)
    }

}
#endif
