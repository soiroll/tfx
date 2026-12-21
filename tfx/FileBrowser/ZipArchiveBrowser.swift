#if os(macOS)
import Darwin
import Foundation

nonisolated struct ZipArchiveLocation: Hashable {
    let archiveURL: URL
    let innerPath: String
    var isRoot: Bool { innerPath.isEmpty }
}

nonisolated struct ZipDirectoryListing: Sendable {
    let archiveURL: URL
    let entries: [ZipArchiveEntry]
}

nonisolated struct ZipArchiveEntry: Sendable {
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
}

nonisolated enum ZipArchiveBrowserError: LocalizedError {
    case invalidArchive(URL)
    case unsupportedWrite
    case unsupportedFormat
    case limitExceeded
    case invalidEntry(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArchive(url): return String(localized: "Cannot read zip archive: \(url.path)")
        case .unsupportedWrite: return String(localized: "Writing into zip archives is not supported.")
        case .unsupportedFormat: return String(localized: "Unsupported or malformed zip format.")
        case .limitExceeded: return String(localized: "Zip archive exceeds extraction limits.")
        case let .invalidEntry(path): return String(localized: "Cannot copy unsafe zip entry: \(path)")
        }
    }
}

nonisolated enum ZipArchiveBrowser {
    static let maxMaterializedNodes = SafeFileCopier.maxTreeEntries
    static let maxMaterializedDirectoryPathBytes = 64 * 1024 * 1024

    static func location(for url: URL) -> ZipArchiveLocation? {
        let standardizedURL = url.standardizedFileURL
        let pathComponents = standardizedURL.pathComponents
        for index in pathComponents.indices {
            guard pathComponents[index].lowercased().hasSuffix(".zip") else { continue }
            let archivePath = NSString.path(withComponents: Array(pathComponents[...index]))
            let archiveURL = URL(fileURLWithPath: archivePath).standardizedFileURL
            guard isZipArchive(archiveURL) else { continue }
            let innerPath = pathComponents.dropFirst(index + 1).joined(separator: "/")
            guard innerPath.isEmpty || (try? validatedPath(innerPath, directory: false)) != nil else { return nil }
            return ZipArchiveLocation(archiveURL: archiveURL, innerPath: innerPath)
        }
        return nil
    }

    static func isZipArchive(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "zip" else { return false }
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Validate the original entry before constructing a URL, which would otherwise normalize dot segments.
    static func validatedPath(_ rawPath: String, directory: Bool) throws -> String {
        let path = directory && rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 4096, components.count <= 128,
              !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw ZipArchiveBrowserError.invalidEntry(rawPath)
        }
        return path
    }

    static func virtualURL(archiveURL: URL, innerPath: String) -> URL {
        // All callers construct virtual URLs from entries validated by ZipArchiveReader.
        guard !innerPath.isEmpty, let path = try? validatedPath(innerPath, directory: false) else {
            return archiveURL.standardizedFileURL
        }
        return archiveURL.standardizedFileURL.appendingPathComponent(path)
    }

    static func entries(in directory: URL) throws -> [ZipArchiveEntry] {
        guard let location = location(for: directory) else { return [] }
        return try prepareDirectory(location).entries
    }

    static func prepareDirectory(_ location: ZipArchiveLocation,
                                 cancellation: DirectoryLoadCancellation? = nil) throws -> ZipDirectoryListing {
        let reader = try ZipArchiveReader(url: location.archiveURL, progress: cancellation?.progress)
        let prefix = location.innerPath.isEmpty ? "" : location.innerPath + "/"
        var foundDirectory = location.isRoot
        var entriesByPath: [String: ZipArchiveEntry] = [:]
        for entry in reader.entries {
            try reader.checkDeadline(cancellation?.progress)
            if entry.name == location.innerPath && entry.isDirectory { foundDirectory = true }
            guard entry.name.hasPrefix(prefix) else { continue }
            foundDirectory = true
            guard !isAppleDouble(entry.name) else { continue }
            let remaining = entry.name.dropFirst(prefix.count)
            let first = remaining.prefix(while: { $0 != "/" })
            guard !first.isEmpty else { continue }
            let childPath = prefix + first
            let isDirectory = entry.isDirectory || first.endIndex != remaining.endIndex
                || entriesByPath[childPath]?.isDirectory == true
            entriesByPath[childPath] = ZipArchiveEntry(path: childPath, isDirectory: isDirectory,
                                                       size: isDirectory ? 0 : Int64(entry.size), modified: nil)
        }
        guard foundDirectory else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var comparisonsUntilCheck = 256
        let entries = try entriesByPath.values.sorted {
            comparisonsUntilCheck -= 1
            if comparisonsUntilCheck == 0 {
                try reader.checkDeadline(cancellation?.progress)
                comparisonsUntilCheck = 256
            }
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        try reader.checkDeadline(cancellation?.progress)
        return ZipDirectoryListing(archiveURL: location.archiveURL, entries: entries)
    }

    static func canCopyFromArchive(_ url: URL) -> Bool { location(for: url)?.innerPath.isEmpty == false }

    static func materializedURL(for virtualURL: URL, progress: Progress? = nil) throws -> URL {
        guard let location = location(for: virtualURL), !location.isRoot else { return virtualURL }
        let reader = try ZipArchiveReader(url: location.archiveURL)
        guard let entry = reader.entries.first(where: { $0.name == location.innerPath && !$0.isDirectory }),
              !isAppleDouble(entry.name) else { throw ZipArchiveBrowserError.invalidEntry(location.innerPath) }
        guard entry.size <= ZipArchiveReader.maxPreviewBytes else { throw ZipArchiveBrowserError.limitExceeded }
        // Materialize fresh bytes for each request. The private cache has bounded on-disk usage.
        return try PreviewCache.shared.materialize(name: (entry.name as NSString).lastPathComponent,
                                                    size: entry.size) { destination in
            var budget = ZipArchiveReader.maxPreviewBytes
            try reader.write(entry, to: destination, remainingBudget: &budget, progress: progress)
        }
    }

    static func totalSize(of virtualURL: URL, progress: Progress? = nil,
                          deadline: ContinuousClock.Instant? = nil) throws -> Int64 {
        guard let location = location(for: virtualURL) else { return 0 }
        let reader = try ZipArchiveReader(url: location.archiveURL, deadline: deadline, progress: progress)
        let prefix = location.innerPath + "/"
        var total: UInt64 = 0
        for entry in reader.entries {
            try reader.checkDeadline(progress)
            guard !isAppleDouble(entry.name),
                  (entry.name == location.innerPath || entry.name.hasPrefix(prefix)) else { continue }
            let (sum, overflow) = total.addingReportingOverflow(entry.size)
            total = overflow ? ZipArchiveReader.maxExtractedBytes : min(ZipArchiveReader.maxExtractedBytes, sum)
        }
        return Int64(total)
    }

    static func copyVirtualItem(_ virtualURL: URL, into targetDirectory: URL) throws -> [URL] {
        let destination = uniqueDestination(for: virtualURL.lastPathComponent, in: targetDirectory)
        return [try copyVirtualItem(virtualURL, to: destination, progress: nil)]
    }

    static func copyVirtualItem(_ virtualURL: URL, to destination: URL, progress: Progress?) throws -> URL {
        var budget = ZipArchiveReader.maxExtractedBytes
        return try copyVirtualItem(virtualURL, to: destination, progress: progress, remainingBudget: &budget)
    }

    static func copyVirtualItem(_ virtualURL: URL, to destination: URL, progress: Progress?,
                                remainingBudget: inout UInt64,
                                deadline: ContinuousClock.Instant? = nil) throws -> URL {
        guard let location = location(for: virtualURL), !location.isRoot else {
            throw ZipArchiveBrowserError.invalidEntry(virtualURL.path)
        }
        let targetDirectory = destination.deletingLastPathComponent()
        guard self.location(for: targetDirectory) == nil else { throw ZipArchiveBrowserError.unsupportedWrite }
        let reader = try ZipArchiveReader(url: location.archiveURL, deadline: deadline, progress: progress)
        let prefix = location.innerPath + "/"
        let selected = reader.entries.filter {
            !isAppleDouble($0.name) && ($0.name == location.innerPath || $0.name.hasPrefix(prefix))
        }
        guard !selected.isEmpty else { throw ZipArchiveBrowserError.invalidEntry(location.innerPath) }
        let isDirectory = selected.contains { $0.isDirectory || $0.name.hasPrefix(prefix) }
        if isDirectory {
            try validateMaterializedNodeCount(selected, reader: reader, prefix: prefix, progress: progress)
        }
        let staging = try SafeFileCopier.makePrivateDirectory(in: targetDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("payload")
        if isDirectory {
            try extractTree(selected, reader: reader, prefix: prefix, to: payload, budget: &remainingBudget, progress: progress)
        } else {
            try reader.write(selected[0], to: payload, remainingBudget: &remainingBudget, progress: progress)
        }
        try reader.checkDeadline(progress)
        try SafeFileCopier.renameExclusive(payload, destination)
        return destination
    }

    static func extractArchive(_ archiveURL: URL, to destination: URL) throws {
        let reader = try ZipArchiveReader(url: archiveURL)
        try validateMaterializedNodeCount(reader.entries, reader: reader, prefix: "")
        let staging = try SafeFileCopier.makePrivateDirectory(in: destination.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("payload", isDirectory: true)
        var budget = ZipArchiveReader.maxExtractedBytes
        // AppleDouble metadata is kept as ordinary files on full extraction.
        try extractTree(reader.entries, reader: reader, prefix: "", to: payload, budget: &budget)
        try reader.checkDeadline(nil)
        try SafeFileCopier.renameExclusive(payload, destination)
    }

    static func validateMaterializedNodeCount(_ entries: [ZipArchiveReader.Entry], reader: ZipArchiveReader,
                                              prefix: String, progress: Progress? = nil) throws {
        var directories: Set<String> = [""]
        var directoryPathBytes = 0
        var fileCount = 0
        for entry in entries {
            try reader.checkDeadline(progress)
            guard entry.name.hasPrefix(prefix) else { continue }
            let relative = String(entry.name.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            let components = relative.split(separator: "/").map(String.init)
            let directoryComponentCount = entry.isDirectory ? components.count : components.count - 1
            var path = ""
            for component in components.prefix(directoryComponentCount) {
                try reader.checkDeadline(progress)
                path += path.isEmpty ? component : "/" + component
                if !directories.contains(path) {
                    let (totalPathBytes, overflow) = directoryPathBytes.addingReportingOverflow(path.utf8.count)
                    guard !overflow, totalPathBytes <= maxMaterializedDirectoryPathBytes else {
                        throw ZipArchiveBrowserError.limitExceeded
                    }
                    directoryPathBytes = totalPathBytes
                    directories.insert(path)
                }
                guard directories.count + fileCount <= maxMaterializedNodes else {
                    throw ZipArchiveBrowserError.limitExceeded
                }
            }
            if !entry.isDirectory {
                fileCount += 1
                guard directories.count + fileCount <= maxMaterializedNodes else {
                    throw ZipArchiveBrowserError.limitExceeded
                }
            }
        }
    }

    private static func extractTree(_ entries: [ZipArchiveReader.Entry], reader: ZipArchiveReader, prefix: String,
                                    to root: URL, budget: inout UInt64, progress: Progress? = nil) throws {
        try reader.checkDeadline(progress)
        guard mkdir(root.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try reader.applyQuarantine(to: root)
        var directories: Set<String> = [""]
        for entry in entries {
            try reader.checkDeadline(progress)
            if !entry.name.hasPrefix(prefix) { continue } // The selected directory's own marker.
            let relative = String(entry.name.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            let components = relative.split(separator: "/").map(String.init)
            var directory = root
            var path = ""
            for component in (entry.isDirectory ? components : Array(components.dropLast())) {
                try reader.checkDeadline(progress)
                path += path.isEmpty ? component : "/" + component
                directory.appendPathComponent(component, isDirectory: true)
                if directories.insert(path).inserted {
                    // An existing node here is a case/Unicode collision or contradictory directory entry.
                    guard mkdir(directory.path, 0o700) == 0 else { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
                    try reader.applyQuarantine(to: directory)
                }
            }
            if !entry.isDirectory {
                try reader.write(entry, to: root.appendingPathComponent(relative), remainingBudget: &budget, progress: progress)
            }
        }
    }

    private static func isAppleDouble(_ path: String) -> Bool { path == "__MACOSX" || path.hasPrefix("__MACOSX/") }

    private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 2
        var info = stat()
        while lstat(candidate.path, &info) == 0 {
            let alternate = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            candidate = directory.appendingPathComponent(alternate)
            index += 1
        }
        return candidate
    }
}

/// Each extraction creates a unique private directory. No path derived from an
/// archive's filename can resolve to content in a previous materialization.
private nonisolated final class PreviewCache: @unchecked Sendable {
    static let shared = PreviewCache()
    private let lock = NSLock()
    private let maxBytes: UInt64 = 256 * 1024 * 1024
    private let maxCount = 64
    private var cached: [(url: URL, size: UInt64)] = []
    private var totalBytes: UInt64 = 0
    private var cacheRoot: URL?

    init() { atexit { PreviewCache.shared.cleanup() } }

    func materialize(name: String, size: UInt64, write: (URL) throws -> Void) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        while totalBytes + size > maxBytes || cached.count >= maxCount {
            guard !cached.isEmpty else { throw ZipArchiveBrowserError.limitExceeded }
            let oldest = cached[0]
            do { try FileManager.default.removeItem(at: oldest.url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
            cached.removeFirst()
            totalBytes -= oldest.size
        }
        let root = try ensureCacheRoot()
        let directory = try SafeFileCopier.makePrivateDirectory(in: root)
        let destination = directory.appendingPathComponent(name)
        do { try write(destination) }
        catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        cached.append((directory, size))
        totalBytes += size
        return destination
    }

    private func ensureCacheRoot() throws -> URL {
        if let cacheRoot { return cacheRoot }

        let parent = PortablePaths.directory()
        try PortablePaths.ensureDirectory(at: parent)
        let root = parent.appendingPathComponent(
            ".tfx-preview-cache-\(UUID().uuidString)",
            isDirectory: true
        )
        guard mkdir(root.path, 0o700) == 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSFilePathErrorKey: root.path]
            )
        }
        cacheRoot = root
        return root
    }

    private func cleanup() {
        lock.lock()
        defer { lock.unlock() }
        for item in cached { try? FileManager.default.removeItem(at: item.url) }
        cached.removeAll()
        totalBytes = 0
        if let cacheRoot {
            try? FileManager.default.removeItem(at: cacheRoot)
            self.cacheRoot = nil
        }
    }
}
#endif
