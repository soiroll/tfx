#if os(macOS)
import Foundation
import Darwin

/// Orders enumeration against source registration across their worker queues.
nonisolated final class DirectoryWatchReadiness: @unchecked Sendable {
    private let lock = NSLock()
    private var registered = false
    private var listingStarted = false
    private var catchUpNeeded = false

    func markListingStarted() {
        lock.lock()
        if !registered { listingStarted = true } else { catchUpNeeded = false }
        lock.unlock()
    }

    func markRegistered() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !registered else { return false }
        registered = true
        catchUpNeeded = listingStarted
        return listingStarted
    }
    func consumeCatchUp() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let result = catchUpNeeded
        catchUpNeeded = false
        return result
    }
}

/// Limits blocked filesystem probes while retaining only the newest queued request.
final class DirectoryWatcherPreparationExecutor {
    private var activeCount = 0
    private var pending: (@Sendable () -> Void)?

    func submit(_ operation: @escaping @Sendable () -> Void) {
        guard activeCount < 2 else {
            pending = operation
            return
        }
        activeCount += 1
        DispatchQueue.global(qos: .utility).async { [weak self] in
            operation()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.activeCount -= 1
                if let next = self.pending {
                    self.pending = nil
                    self.submit(next)
                }
            }
        }
    }
}

extension FileBrowserModel {
    /// Replace the current directory watcher with one targeting `url`.
    ///
    /// Wired up from `init` through a Combine subscription on
    /// `$currentDirectory`, so this runs once at startup and again on every
    /// navigation. Zip-archive virtual paths and missing directories are
    /// skipped because there is nothing meaningful to watch.
    func startWatchingDirectory(_ url: URL) {
        watcherGeneration += 1
        let generation = watcherGeneration
        watcherCancellation?.cancel()
        let cancellation = DirectoryLoadCancellation()
        watcherCancellation = cancellation
        let readiness = DirectoryWatchReadiness()
        watcherReadiness = readiness
        directoryWatcher?.stop()
        directoryWatcher = nil

        watcherPreparationExecutor.submit { [weak self] in
            guard !cancellation.isCancelled, ZipArchiveBrowser.location(for: url) == nil else { return }
            // Remote shares do not provide reliable local vnode events.
            if let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey]),
               values.volumeIsLocal == false { return }
            guard !cancellation.isCancelled else { return }
            let fd = Darwin.open(url.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { return }
            var info = stat()
            guard !cancellation.isCancelled, fstat(fd, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR else {
                close(fd)
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled, self.watcherGeneration == generation else {
                    close(fd)
                    return
                }
                let watcher = DirectoryWatcher(url: url) { [weak self] in
                    guard let self, self.watcherGeneration == generation else { return }
                    self.handleExternalDirectoryChange()
                }
                watcher.start(fileDescriptor: fd, onRegistered: { [weak self] in
                    guard readiness.markRegistered(), !cancellation.isCancelled else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !cancellation.isCancelled,
                              self.watcherGeneration == generation, readiness.consumeCatchUp() else { return }
                        self.reload()
                    }
                })
                self.directoryWatcher = watcher
            }
        }
    }

    /// Reload triggered by an external file-system change.
    ///
    /// The watcher already debounces by ~250ms, and `reload()` cancels any
    /// in-flight load before starting a fresh one, so this is safe to call
    /// even when tfx itself triggered the change.
    private func handleExternalDirectoryChange() {
        reload()
    }
}

#endif
