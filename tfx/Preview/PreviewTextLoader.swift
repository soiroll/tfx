#if os(macOS)
import Darwin
import Foundation

/// Shared file loader for the text-based previews (raw text, JSON, CSV).
///
/// Each of those views previously called `String(contentsOf:)` /
/// `Data(contentsOf:)` directly, with no upper bound on the bytes
/// pulled into memory. A pathological file (a several-GB log or an
/// intentionally crafted bomb dropped into a watched folder) would
/// blow out tfx's resident memory just by being selected.
///
/// The loader caps the eagerly read size at `maxBytes` and returns a
/// `.tooLarge` sentinel above the cap so each preview can render a
/// neutral "file too large to preview" message instead of attempting
/// the load. Network-mounted or FileProvider-backed files report the
/// metadata size cheaply, so the cap check is essentially free.
nonisolated enum PreviewTextLoader {
    /// Hard cap on the bytes a single text-based preview will load
    /// into memory. 50 MB comfortably fits typical source files, logs,
    /// and CSV dumps while keeping a misbehaving file from exhausting
    /// the process. Larger limits would mostly hurt UX (long parse
    /// time) without unlocking realistic use cases.
    static let maxBytes: Int64 = 50 * 1024 * 1024

    enum Outcome {
        case success(String)
        case tooLarge(actualBytes: Int64)
    }

    static func load(at url: URL) -> Outcome {
        load(at: url, limit: Int(maxBytes))
    }

    static func load(at url: URL, limit: Int) -> Outcome {
        do {
            let data = try readRegularFile(url, limit: limit)
            return .success(String(decoding: data, as: UTF8.self))
        } catch let error as SizeLimitExceeded {
            return .tooLarge(actualBytes: error.size)
        } catch {
            return .success("")
        }
    }

    private struct SizeLimitExceeded: Error {
        let size: Int64
    }

    /// Check the opened descriptor and enforce the budget even if the file grows.
    static func readRegularFile(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        return try readRegularDescriptor(fd, limit: limit)
    }

    // Takes ownership of the descriptor, including on failure.
    static func readRegularDescriptor(_ fd: Int32, limit: Int) throws -> Data {
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        guard info.st_size <= limit else { throw SizeLimitExceeded(size: info.st_size) }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        while let chunk = try file.read(upToCount: min(1 << 20, limit - data.count + 1)),
              !chunk.isEmpty {
            if chunk.count > limit - data.count {
                throw SizeLimitExceeded(size: Int64(data.count + chunk.count))
            }
            data.append(chunk)
        }
        return data
    }

    /// User-visible label for the "too big to preview" placeholder.
    /// Built from `ByteCountFormatter` so the user sees the same units
    /// Finder shows (e.g. `120 MB`).
    static func tooLargeMessage(actualBytes: Int64) -> String {
        tooLargeMessage(actualBytes: actualBytes, limit: maxBytes)
    }

    static func tooLargeMessage(actualBytes: Int64, limit: Int64) -> String {
        let actual = ByteCountFormatter.string(fromByteCount: actualBytes, countStyle: .file)
        let formattedLimit = ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)
        return String(localized: "File too large to preview (\(actual) / limit \(formattedLimit)).")
    }
}
#endif
