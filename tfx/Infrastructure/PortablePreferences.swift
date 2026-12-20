#if os(macOS)
import Combine
import CoreFoundation
import Darwin
import Foundation
import SwiftUI

/// Per-copy UI state stored beside the application bundle. The cached
/// values are safe to read from rendering and diagnostic code on any thread.
nonisolated final class PortablePreferences: @unchecked Sendable {
    static let shared = PortablePreferences(
        fileURL: PortablePaths.directory().appendingPathComponent("state.plist")
    )

    static let didChange = Notification.Name("PortablePreferences.didChange")
    private let fileURL: URL
    private let lock = NSLock()
    private var values: [String: Value] = [:]
    private var pending: [String: Change] = [:]
    private var migrationSnapshot: [String: Value]?
    private var lastFailure: String?

    private enum Kind {
        case bool, double, string, strings, data
    }

    // Explicitly allow UI state only. Security approvals and any other
    // application defaults remain in their original OS preferences domain.
    private static let keys: [String: Kind] = [
        "TerminalFileManager.isPreviewVisible": .bool,
        "TerminalFileManager.isSplitViewVisible": .bool,
        "TerminalFileManager.isFolderTreeVisible": .bool,
        "TerminalFileManager.isTerminalPaneVisible": .bool,
        "TerminalFileManager.terminalPaneHeight": .double,
        "TerminalFileManager.activePane": .string,
        "TerminalFileManager.activeArea": .string,
        "TerminalFileManager.folderTreeWidth": .double,
        "TerminalFileManager.previewWidth": .double,
        "TerminalFileManager.fileNameColumnWidth": .double,
        "TerminalFileManager.fileColumnWidths": .string,
        "TerminalFileManager.fileColumnConfiguration": .string,
        "TerminalFileManager.leftDirectory": .string,
        "TerminalFileManager.rightDirectory": .string,
        "TerminalFileManager.leftTabs": .data,
        "TerminalFileManager.rightTabs": .data,
        "TerminalFileManager.pinnedFolders": .strings,
        "TerminalFileManager.sidebarPinnedCollapsed": .bool,
        "TerminalFileManager.sidebarDisksCollapsed": .bool,
        "TerminalFileManager.sidebarFoldersCollapsed": .bool,
        "TerminalFileManager.configEditorPath": .string,
        "Preview.showsRawSource": .bool,
        "Developer.showsPerformanceLogs": .bool,
        "Developer.showsPaneLayoutLogs": .bool,
        "NSWindow Frame TerminalFileManagerWindow": .string,
    ]

    private enum Value: Equatable {
        case bool(Bool), double(Double), string(String), strings([String]), data(Data)

        init?(object: Any, kind: Kind) {
            switch kind {
            case .bool:
                guard let value = object as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
                self = .bool(value.boolValue)
            case .double:
                guard let number = object as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let value = object as? Double, value.isFinite else { return nil }
                self = .double(value)
            case .string:
                guard let value = object as? String else { return nil }
                self = .string(value)
            case .strings:
                guard let value = object as? [String] else { return nil }
                self = .strings(value)
            case .data:
                guard let value = object as? Data else { return nil }
                self = .data(value)
            }
        }

        var object: Any {
            switch self {
            case .bool(let value): value
            case .double(let value): value
            case .string(let value): value
            case .strings(let value): value
            case .data(let value): value
            }
        }
    }

    private enum Change {
        case set(Value), remove

        var value: Value? {
            switch self {
            case .set(let value): value
            case .remove: nil
            }
        }
    }

    init(
        fileURL: URL,
        legacyDefaults: UserDefaults = .standard,
        legacyDomainName: String? = Bundle.main.bundleIdentifier
    ) {
        self.fileURL = fileURL
        do {
            try withFileLock {
                try loadInitialState(legacyDefaults: legacyDefaults, domainName: legacyDomainName)
                if let migrationSnapshot {
                    try writeState(migrationSnapshot)
                    self.migrationSnapshot = nil
                }
            }
        } catch {
            // A read-only directory may still contain usable state. Atomic
            // replacement allows a safe read even if the lock can't be opened.
            try? loadInitialState(legacyDefaults: legacyDefaults, domainName: legacyDomainName)
            reportFailure(error)
        }
    }

    func object(forKey key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]?.object
    }

    func bool(forKey key: String) -> Bool {
        object(forKey: key) as? Bool ?? false
    }

    func double(forKey key: String) -> Double {
        object(forKey: key) as? Double ?? 0
    }

    func string(forKey key: String) -> String? {
        object(forKey: key) as? String
    }

    func stringArray(forKey key: String) -> [String]? {
        object(forKey: key) as? [String]
    }

    func data(forKey key: String) -> Data? {
        object(forKey: key) as? Data
    }

    func set(_ object: Any?, forKey key: String) {
        guard let kind = Self.keys[key] else { return }
        let change: Change
        if let object {
            guard let value = Value(object: object, kind: kind) else { return }
            change = .set(value)
        } else {
            change = .remove
        }

        lock.lock()
        let original = values
        pending[key] = change
        values[key] = change.value
        do {
            try withFileLock {
                // Re-read under the interprocess lock so that writes from
                // another instance to unrelated keys survive our update.
                let onDisk = try readState()
                var merged = onDisk ?? migrationSnapshot ?? [:]
                for (key, change) in pending {
                    merged[key] = change.value
                }
                if onDisk != merged {
                    try writeState(merged)
                }
                values = merged
                pending.removeAll()
                migrationSnapshot = nil
                lastFailure = nil
            }
        } catch {
            // Keep the latest UI state usable in this process and retry
            // pending changes on the next write. A corrupt file is untouched.
            reportFailure(error)
        }
        let changedKeys = Self.keys.keys.filter { original[$0] != values[$0] }
        lock.unlock()

        for key in changedKeys {
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["key": key])
        }
    }

    private func loadInitialState(legacyDefaults: UserDefaults, domainName: String?) throws {
        if let existing = try readState() {
            values = existing
            migrationSnapshot = nil
        } else {
            // The persisted app domain excludes registration defaults, global
            // preferences, and transient command-line argument overrides.
            let legacy = domainName.flatMap { legacyDefaults.persistentDomain(forName: $0) } ?? [:]
            values = Self.keys.reduce(into: [:]) { result, pair in
                if let object = legacy[pair.key] {
                    result[pair.key] = Value(object: object, kind: pair.value)
                }
            }
            migrationSnapshot = values
        }
    }

    private func readState() throws -> [String: Value]? {
        let descriptor = open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY | O_NOFOLLOW)
        if descriptor < 0 && errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw Self.posixError() }
        let data = try PreviewTextLoader.readRegularDescriptor(descriptor, limit: Int(PreviewTextLoader.maxBytes))
        guard let objects = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        var result: [String: Value] = [:]
        // Unknown keys are ignored. An unchanged state file is left intact;
        // a subsequent write serializes the allowed keys exclusively.
        for (key, kind) in Self.keys {
            guard let object = objects[key] else { continue }
            guard let value = Value(object: object, kind: kind) else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            result[key] = value
        }
        return result
    }

    private func withFileLock(_ body: () throws -> Void) throws {
        // Lock a separate inode: the state file itself is replaced atomically.
        let lockURL = fileURL.appendingPathExtension("lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw Self.posixError() }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.posixError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & (S_IRWXG | S_IRWXO) == 0, info.st_nlink == 1 else {
            throw POSIXError(.EPERM)
        }

        // A suspended instance must not freeze the UI of another one.
        // Briefly retry contended locks, then keep pending changes in memory.
        let deadline = DispatchTime.now().uptimeNanoseconds + 100_000_000
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EINTR || errno == EWOULDBLOCK else { throw Self.posixError() }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { throw POSIXError(.ETIMEDOUT) }
            usleep(5_000)
        }
        try body()
    }

    private func writeState(_ state: [String: Value]) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: state.mapValues(\.object), format: .binary, options: 0
        )
        guard data.count <= PreviewTextLoader.maxBytes else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Portable UI state exceeds the file size limit."])
        }
        // mkstemp creates the sibling file with private permissions.
        // Rename publishes the complete contents in one operation.
        var temporaryPath = Array(fileURL.path.appending(".XXXXXX").utf8CString)
        let descriptor = mkstemp(&temporaryPath)
        guard descriptor >= 0 else { throw Self.posixError() }
        let path = String(cString: temporaryPath)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            unlink(path)
        }
        guard fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else { throw Self.posixError() }

        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(path, fileURL.path) == 0 else { throw Self.posixError() }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func reportFailure(_ error: Error) {
        let message = error.localizedDescription
        guard message != lastFailure else { return }
        lastFailure = message
        NSLog("[tfx] Unable to persist portable UI state at %@: %@", fileURL.path, message)
    }
}

/// Re-renders the SwiftUI consumer when its key changes, including writes
/// made by other views, menu commands and direct calls to the shared store.
private final class PortableStorageObservation: ObservableObject {
    private var subscription: AnyCancellable?

    init(store: PortablePreferences, key: String) {
        subscription = NotificationCenter.default.publisher(for: PortablePreferences.didChange)
            .filter { ($0.object as? PortablePreferences) === store && $0.userInfo?["key"] as? String == key }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

@propertyWrapper
struct PortableStorage<Value>: DynamicProperty {
    private let key: String
    private let defaultValue: Value
    private let store: PortablePreferences
    @ObservedObject private var observation: PortableStorageObservation

    init(wrappedValue: Value, _ key: String, store: PortablePreferences = .shared) {
        self.key = key
        self.defaultValue = wrappedValue
        self.store = store
        self.observation = PortableStorageObservation(store: store, key: key)
    }

    var wrappedValue: Value {
        get { store.object(forKey: key) as? Value ?? defaultValue }
        nonmutating set { store.set(newValue, forKey: key) }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}
#endif
