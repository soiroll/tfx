#if os(macOS)
import AppKit
import Darwin

struct EditorDocument {
    static let maximumBytes = 1 << 20
    let url: URL
    private(set) var original: Data
    private(set) var stamp: SafeFileCopier.FileStamp
    let hasBOM: Bool
    let usesCRLF: Bool
    var text: String

    static func open(_ url: URL) throws -> Self {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw EditorError.unsupported }
        defer { Darwin.close(descriptor) }
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_nlink == 1, value.st_size <= maximumBytes, access(url.path, W_OK) == 0 else { throw EditorError.unsupported }
        var volume = statfs()
        guard statfs(url.path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw EditorError.unsupported }
        let data = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes, data.count == value.st_size, SafeFileCopier.currentStamp(url) == SafeFileCopier.FileStamp(value) else { throw EditorError.unsupported }
        return try decode(url: url, data: data, stamp: SafeFileCopier.FileStamp(value))
    }

    static func decode(url: URL, data: Data, stamp: SafeFileCopier.FileStamp) throws -> Self {
        let bom = data.starts(with: [0xef, 0xbb, 0xbf])
        let body = bom ? data.dropFirst(3) : data[...]
        guard let source = String(data: body, encoding: .utf8),
              !source.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && ![9, 10, 13].contains($0.value) }) else { throw EditorError.unsupported }
        let crlf = source.contains("\r\n")
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.contains("\r"), !crlf || !source.replacingOccurrences(of: "\r\n", with: "").contains("\n") else { throw EditorError.unsupported }
        return Self(url: url, original: data, stamp: stamp, hasBOM: bom, usesCRLF: crlf, text: normalized)
    }

    private static func readOriginal(_ url: URL, expected: SafeFileCopier.FileStamp) throws -> Data {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw EditorError.externalChange }
        defer { Darwin.close(descriptor) }
        var value = stat()
        guard fstat(descriptor, &value) == 0, SafeFileCopier.FileStamp(value) == expected,
              value.st_size <= maximumBytes else { throw EditorError.externalChange }
        let data = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).read(upToCount: maximumBytes + 1) ?? Data()
        guard SafeFileCopier.currentStamp(url) == expected, data.count == value.st_size, data.count <= maximumBytes else { throw EditorError.externalChange }
        return data
    }

    func encoded(_ text: String) -> Data {
        var data = hasBOM ? Data([0xef, 0xbb, 0xbf]) : Data()
        data.append(Data((usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text).utf8))
        return data
    }

    mutating func save(_ text: String) throws {
        let data = encoded(text)
        guard data.count <= Self.maximumBytes else { throw EditorError.tooLarge }
        var publishedStamp: SafeFileCopier.FileStamp?
        let parent = url.deletingLastPathComponent()
        let directory = try SafeFileCopier.makePrivateDirectory(in: parent)
        let staging = directory.appendingPathComponent("content")
        var preserveRecovery = false
        defer { if !preserveRecovery { try? FileManager.default.removeItem(at: directory) } }
        try SafeFileCopier.withMutationLock {
            guard SafeFileCopier.currentStamp(url) == stamp, try Self.readOriginal(url, expected: stamp) == original else { throw EditorError.externalChange }
            try FileManager.default.copyItem(at: url, to: staging)
            let handle = try FileHandle(forWritingTo: staging)
            do {
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard SafeFileCopier.currentStamp(url) == stamp, try Self.readOriginal(url, expected: stamp) == original else { throw EditorError.externalChange }
            guard let payload = SafeFileCopier.currentStamp(staging) else { throw EditorError.externalChange }
            guard renamex_np(staging.path, url.path, UInt32(RENAME_SWAP)) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            // The displaced original remains available until its identity and content are checked.
            guard let displaced = SafeFileCopier.currentStamp(staging), displaced.sameAfterRename(as: stamp),
                  (try? Self.readOriginal(staging, expected: displaced)) == original else {
                guard let current = SafeFileCopier.currentStamp(url), current.sameAfterRename(as: payload),
                      renamex_np(staging.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
                    preserveRecovery = true
                    throw EditorError.recovery(staging)
                }
                throw EditorError.externalChange
            }
            guard let published = SafeFileCopier.currentStamp(url), published.sameAfterRename(as: payload),
                  (try? Self.readOriginal(url, expected: published)) == data else {
                preserveRecovery = true
                throw EditorError.recovery(staging)
            }
            publishedStamp = published
        }
        guard let current = publishedStamp else { throw EditorError.externalChange }
        stamp = current
        original = data
        self.text = text
    }
}

enum EditorError: LocalizedError {
    case unsupported
    case tooLarge
    case externalChange
    case recovery(URL)
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "The edited file exceeds 1 MiB. Your edits have been kept."
        case .unsupported: return "This file can only be previewed."
        case .externalChange: return "The file changed outside the editor. Your edits have been kept."
        case let .recovery(url): return "The file changed during saving. Recovery content is at \(url.path). Your edits have been kept."
        }
    }
}
#endif
