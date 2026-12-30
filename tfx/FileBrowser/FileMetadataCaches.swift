#if os(macOS)
import Foundation

final class FileKindCache {
    nonisolated static let shared = FileKindCache()

    nonisolated(unsafe) private let cache = NSCache<NSString, NSString>()

    nonisolated func kind(for url: URL, isDirectory: Bool) -> String {
        let key = NSString(string: url.path)
        if let cachedKind = cache.object(forKey: key) {
            return cachedKind as String
        }
        // Cache miss: return the cheap fallback now, fill the
        // accurate localized-type-description in the background.
        // The next render after the fill picks up the real
        // value. Avoids `url.resourceValues(...)` (a possibly
        // slow LaunchServices lookup) on the caller's thread.
        let fallback = isDirectory ? String(localized: "Folder") : url.pathExtension.uppercased()
        fill(url: url, isDirectory: isDirectory)
        return fallback
    }

    /// Pure cache read with no side effects. Used by `FileItem.init`,
    /// which is called for every entry in a freshly-loaded
    /// directory — going through `kind(for:)` there would schedule
    /// N parallel GCD tasks each calling
    /// `URLResourceValues(.localizedTypeDescriptionKey)`, which
    /// triggers a LaunchServices / SQLite stampede (visible as a
    /// flood of "os_unix.c:51044 open(.../DetachedSignatures)"
    /// stderr noise). The metadata-prefetch worker fills the cache
    /// in a single ordered pass instead.
    nonisolated func cachedKind(forKey key: NSString) -> String? {
        return cache.object(forKey: key) as String?
    }

    nonisolated func prefetch(for items: [FileItem], cancellation: MetadataPrefetchCancellation) {
        // Already runs on the background metadata-prefetch
        // queue — do the lookup inline (`fillNow`) instead of
        // re-dispatching each item.
        for (index, item) in items.enumerated() {
            if index.isMultiple(of: 64), cancellation.isCancelled {
                return
            }
            guard !item.isDirectory, !item.isSymbolicLink, !item.isFinderAlias, !item.isArchiveEntry else { continue }
            fillNow(url: item.url, isDirectory: item.isDirectory)
        }
    }

    nonisolated private func fillNow(url: URL, isDirectory: Bool) {
        let key = NSString(string: url.path)
        guard cache.object(forKey: key) == nil else { return }
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey])
        let kind = values?.localizedTypeDescription
            ?? (isDirectory ? String(localized: "Folder") : url.pathExtension.uppercased())
        cache.setObject(NSString(string: kind), forKey: key)
    }

    nonisolated private func fill(url: URL, isDirectory: Bool) {
        DispatchQueue.global(qos: .utility).async {
            self.fillNow(url: url, isDirectory: isDirectory)
        }
    }
}

final class FolderDisplayNameCache: @unchecked Sendable {
    nonisolated static let shared = FolderDisplayNameCache()

    nonisolated(unsafe) private let cache = NSCache<NSString, NSString>()

    private init() {}

    nonisolated func displayName(for url: URL) -> String {
        if url.path == "/" {
            return "/"
        }

        let key = NSString(string: url.standardizedFileURL.path)
        if let cachedName = cache.object(forKey: key) {
            return cachedName as String
        }

        let displayName = FileManager.default.displayName(atPath: url.path)
        let resolvedName = displayName.isEmpty ? url.lastPathComponent : displayName
        cache.setObject(NSString(string: resolvedName), forKey: key)
        return resolvedName
    }
}

final class FileDisplayTextCache: @unchecked Sendable {
    nonisolated static let shared = FileDisplayTextCache()

    nonisolated(unsafe) private let sizeCache = NSCache<NSNumber, NSString>()
    nonisolated(unsafe) private let dateCache = NSCache<NSString, NSString>()
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
    private let dateLock = NSLock()

    private init() {}

    /// Format a byte count with consistent "B / KB / MB / GB /
    /// TB" suffixes regardless of the system locale. `Foundation`'s
    /// `ByteCountFormatter` localizes the smallest unit through
    /// the user's `Locale` and has no override for that — under
    /// a Japanese system it prints "538 バイト" while bigger
    /// files in the same listing still read "KB" / "MB". Rolling
    /// the format by hand sidesteps that mismatch.
    nonisolated func sizeText(byteCount: Int64) -> String {
        let key = NSNumber(value: byteCount)
        if let cachedText = sizeCache.object(forKey: key) {
            return cachedText as String
        }

        let text = formatBytes(byteCount)
        sizeCache.setObject(NSString(string: text), forKey: key)
        return text
    }

    private nonisolated func formatBytes(_ bytes: Int64) -> String {
        // Match `ByteCountFormatter(.file)` semantics: SI-style
        // suffixes (B/KB/MB/…) with 1024 as the unit step. Bytes
        // print as an integer; everything else gets one decimal.
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var size = Double(bytes) / 1024
        var unitIndex = 0
        while size >= 1024, unitIndex < units.count - 1 {
            size /= 1024
            unitIndex += 1
        }
        return String(format: "%.1f %@", size, units[unitIndex])
    }

    nonisolated func dateText(for date: Date?) -> String {
        guard let date else { return "-" }

        let key = NSString(string: String(format: "%.0f", date.timeIntervalSinceReferenceDate))
        if let cachedText = dateCache.object(forKey: key) {
            return cachedText as String
        }

        dateLock.lock()
        let text = dateFormatter.string(from: date)
        dateLock.unlock()
        dateCache.setObject(NSString(string: text), forKey: key)
        return text
    }
}
#endif
