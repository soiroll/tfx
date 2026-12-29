#if os(macOS)
import Darwin
import Foundation
import Combine

/// History is independent of the persistent audit log and scoped to this process.
@MainActor
final class FileOperationHistoryPresentation: ObservableObject {
    static let shared = FileOperationHistoryPresentation()
    @Published var status = "No file operation to undo."
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var logError: String?
}

nonisolated final class FileOperationHistory: @unchecked Sendable {
    static let shared = FileOperationHistory()
    struct Receipt {
        let source: URL
        let destination: URL
        let stamp: SafeFileCopier.FileStamp
        let sourceParent: SafeFileCopier.FileStamp
        let destinationParent: SafeFileCopier.FileStamp
    }
    private let lock = NSRecursiveLock()

    private func publishStatus() {
        let undo = !undoStack.isEmpty
        let redo = !redoStack.isEmpty
        let text = undo ? "Undo available" : unavailableReason
        DispatchQueue.main.async {
            FileOperationHistoryPresentation.shared.status = text
            FileOperationHistoryPresentation.shared.canUndo = undo
            FileOperationHistoryPresentation.shared.canRedo = redo
        }
    }
    private var undoStack: [[Receipt]] = []
    private var redoStack: [[Receipt]] = []
    private var unavailableReason = "No file operation to undo."

    func invalidate(_ reason: String) {
        lock.lock(); defer { lock.unlock() }
        undoStack.removeAll()
        redoStack.removeAll()
        unavailableReason = reason
        publishStatus()
    }

    static func receipt(source: URL, destination: URL, before: SafeFileCopier.FileStamp?,
                        sourceParent: SafeFileCopier.FileStamp?, destinationParent: SafeFileCopier.FileStamp?) -> Receipt? {
        guard let before, let after = SafeFileCopier.currentStamp(destination),
              before.sameAfterRename(as: after),
              after.type == S_IFDIR || (after.type == S_IFREG && after.links == 1),
              let sourceParent, let destinationParent,
              sourceParent.type == S_IFDIR, destinationParent.type == S_IFDIR,
              sourceParent.device == after.device, destinationParent.device == after.device,
              let values = try? destination.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey]),
              values.volumeIsLocal == true, values.volumeIsInternal == true else { return nil }
        return Receipt(source: source, destination: destination, stamp: after,
                       sourceParent: sourceParent, destinationParent: destinationParent)
    }

    func record(_ receipts: [Receipt], eligible: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard eligible else {
            invalidate("The latest file change cannot be undone safely.")
            return
        }
        guard !receipts.isEmpty else { return }
        undoStack.append(receipts)
        redoStack.removeAll()
        publishStatus()
    }

    private func sameParent(_ url: URL, _ expected: SafeFileCopier.FileStamp) -> Bool {
        guard let actual = SafeFileCopier.currentStamp(url) else { return false }
        return actual.device == expected.device && actual.inode == expected.inode && actual.type == S_IFDIR
    }

    struct Applied {
        let receipts: [Receipt]
        let logError: String?
    }

    private func vacantOrSameNameAlias(_ to: URL, from: URL, stamp: SafeFileCopier.FileStamp) -> Bool {
        if let target = SafeFileCopier.currentStamp(to) {
            return to.deletingLastPathComponent().standardizedFileURL == from.deletingLastPathComponent().standardizedFileURL
                && to.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() == from.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
                && target.device == stamp.device && target.inode == stamp.inode
        }
        return vacant(to)
    }

    private func vacant(_ url: URL) -> Bool {
        var value = stat()
        return lstat(url.path, &value) != 0 && errno == ENOENT
    }

    func apply(redo: Bool, writeLog: (String, [FileOperationLog.Item], String) -> String? = { FileOperationLog.write(kind: $0, items: $1, result: $2) }) throws -> Applied {
        lock.lock(); defer { lock.unlock() }
        guard let entries = (redo ? redoStack : undoStack).last else {
            throw failure(redo ? "No file operation to redo." : unavailableReason)
        }
        var completed: [Receipt] = []
        var unknown = Set<URL>()
        do {
            try SafeFileCopier.withMutationLock {
                for entry in entries {
                    let from = redo ? entry.source : entry.destination
                    let to = redo ? entry.destination : entry.source
                    guard let stamp = SafeFileCopier.currentStamp(from), stamp.sameAfterRename(as: entry.stamp),
                          sameParent(entry.source.deletingLastPathComponent(), entry.sourceParent),
                          sameParent(entry.destination.deletingLastPathComponent(), entry.destinationParent),
                          vacantOrSameNameAlias(to, from: from, stamp: stamp) else {
                        throw failure("Undo / Redo stopped because an item or its parent changed, or the destination is occupied.")
                    }
                }
                for entry in entries {
                    let from = redo ? entry.source : entry.destination
                    let to = redo ? entry.destination : entry.source
                    guard let current = SafeFileCopier.currentStamp(from), current.sameAfterRename(as: entry.stamp),
                          sameParent(from.deletingLastPathComponent(), redo ? entry.sourceParent : entry.destinationParent),
                          sameParent(to.deletingLastPathComponent(), redo ? entry.destinationParent : entry.sourceParent) else {
                        throw failure("Undo / Redo stopped because an item changed during the operation.")
                    }
                    try SafeFileCopier.renameExclusive(from, to)
                    completed.append(entry)
                    guard let after = SafeFileCopier.currentStamp(to), after.sameAfterRename(as: entry.stamp) else {
                        unknown.insert(entry.source)
                        throw failure("Undo / Redo completed a rename but the target changed. Verify the resulting files.")
                    }
                }
            }
        } catch {
            let logError = writeLog(redo ? "redo" : "undo", entries.map { entry in
                .init(source: (redo ? entry.source : entry.destination).path,
                      requestedDestination: (redo ? entry.destination : entry.source).path,
                      actualDestination: completed.contains(where: { $0.source == entry.source }) ? (redo ? entry.destination : entry.source).path : nil,
                      conflict: "none", result: unknown.contains(entry.source) ? "unknown" : (completed.contains(where: { $0.source == entry.source }) ? "moved" : "failed"))
            }, !unknown.isEmpty ? "unknown" : (completed.isEmpty ? "failed" : "partialSuccess"))
            invalidate("Undo / Redo history was cleared after an unsuccessful inverse operation.")
            var details: [String: Any] = [
                NSLocalizedDescriptionKey: error.localizedDescription,
                "affectedDirectories": Array(Set(entries.flatMap { [$0.source.deletingLastPathComponent(), $0.destination.deletingLastPathComponent()] }))
            ]
            if let logError { details["operationLogError"] = logError }
            throw NSError(domain: "tfx.FileOperationHistory", code: 2, userInfo: details)
        }
        if redo { redoStack.removeLast(); undoStack.append(entries) }
        else { undoStack.removeLast(); redoStack.append(entries) }
        let logError = writeLog(redo ? "redo" : "undo", entries.map { entry in
            .init(source: (redo ? entry.source : entry.destination).path,
                  requestedDestination: (redo ? entry.destination : entry.source).path,
                  actualDestination: (redo ? entry.destination : entry.source).path,
                  conflict: "none", result: "moved")
        }, "completed")
        publishStatus()
        return Applied(receipts: entries, logError: logError)
    }

    private func failure(_ text: String) -> NSError {
        NSError(domain: "tfx.FileOperationHistory", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}

nonisolated enum FileOperationLog {
    struct Item: Codable {
        let source: String
        let requestedDestination: String
        let actualDestination: String?
        let conflict: String
        let result: String
    }
    struct Record: Codable {
        let id: UUID
        let timestamp: Date
        let kind: String
        let result: String
        let items: [Item]
    }
    static func write(kind: String, items: [Item], result: String,
                      directory overrideDirectory: URL? = nil, settings overrideSettings: FileOperationHistoryConfiguration? = nil) -> String? {
        do {
            let settings = try overrideSettings ?? FileOperationHistoryConfiguration.load()
            guard settings.enabled else { return nil }
            let directory = overrideDirectory ?? PortablePaths.directory()
            try PortablePaths.ensureDirectory(at: directory)
            let lockURL = directory.appendingPathComponent("file-operations.lock")
            let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
            defer { flock(fd, LOCK_UN) }
            let url = directory.appendingPathComponent("file-operations.json")
            var records: [Record] = []
            if FileManager.default.fileExists(atPath: url.path) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                records = try decoder.decode([Record].self, from: Data(contentsOf: url))
            }
            records.append(Record(id: UUID(), timestamp: Date(), kind: kind, result: result, items: items))
            let retained = Array(records.suffix(settings.limit))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(retained)
            try data.write(to: url, options: .atomic)
            return nil
        } catch { return error.localizedDescription }
    }
}

nonisolated struct FileOperationHistoryConfiguration {
    var enabled = true
    var limit = 100

    static func load() throws -> Self {
        let url = PortablePaths.directory().appendingPathComponent("config.toml")
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let data = try BoundedFileReader.readRegularFile(url, limit: 1_048_576)
        guard let source = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return try parse(source)
    }

    static func parse(_ source: String) throws -> Self {
        var result = Self()
        var section = ""
        for raw in source.components(separatedBy: .newlines) {
            let line = raw.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard section == "fileOperations.history" else { continue }
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { continue }
            switch pair[0] {
            case "enabled":
                guard ["true", "false"].contains(pair[1]) else { throw CocoaError(.propertyListReadCorrupt) }
                result.enabled = pair[1] == "true"
            case "limit":
                guard let value = Int(pair[1]), value > 0 else { throw CocoaError(.propertyListReadCorrupt) }
                result.limit = value
            default: break
            }
        }
        return result
    }
}
#endif
