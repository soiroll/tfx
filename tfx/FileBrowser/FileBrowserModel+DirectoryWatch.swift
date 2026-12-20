#if os(macOS)
import Foundation
import Darwin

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
        directoryWatcher?.stop()
        directoryWatcher = nil

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard ZipArchiveBrowser.location(for: url) == nil else { return }
            // Remote shares do not provide reliable local vnode events.
            if let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey]),
               values.volumeIsLocal == false { return }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return }
            let fd = Darwin.open(url.path, O_EVTONLY)
            guard fd >= 0 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.watcherGeneration == generation else {
                    close(fd)
                    return
                }
                let watcher = DirectoryWatcher(url: url) { [weak self] in
                    guard let self, self.watcherGeneration == generation else { return }
                    self.handleExternalDirectoryChange()
                }
                watcher.start(fileDescriptor: fd)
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
