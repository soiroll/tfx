#if os(macOS)
import Darwin
import Foundation

/// User-owned application data. The historical name is retained for callers.
nonisolated enum PortablePaths {
    static func directory(bundleURL: URL = Bundle.main.bundleURL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tfx", isDirectory: true)
    }

    static func ensureDirectory(at directory: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
    }

    /// Import user files without deleting the source or replacing existing data.
    static func migrateConfiguration(from source: URL, to destination: URL,
                                     fileManager: FileManager = .default) throws {
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        try ensureDirectory(at: destination, fileManager: fileManager)
        for name in ["config.toml", "scripts"] {
            let old = source.appendingPathComponent(name)
            let new = destination.appendingPathComponent(name)
            if fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: new.path) {
                let staging = try SafeFileCopier.makePrivateDirectory(in: destination)
                defer { try? fileManager.removeItem(at: staging) }
                let payload = staging.appendingPathComponent(name)
                // A failed copy remains private and can never become a migration result.
                try fileManager.copyItem(at: old, to: payload)
                guard renamex_np(payload.path, new.path, UInt32(RENAME_EXCL)) == 0 else {
                    let code = errno
                    // Only an exclusive-publication collision means another writer won.
                    guard code == EEXIST else {
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                    continue
                }
            }
        }
    }
}
#endif
