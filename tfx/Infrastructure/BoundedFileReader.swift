#if os(macOS)
import Darwin
import Foundation

/// Read regular files within a caller-supplied byte budget.
nonisolated enum BoundedFileReader {
    struct SizeLimitExceeded: Error {
        let size: Int64
    }

    /// Open the file by URL, following symlinks.
    static func readRegularFile(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        return try readRegularDescriptor(fd, limit: limit)
    }

    /// Takes ownership of the descriptor, including on failure. Checks the
    /// opened file type and enforces the budget even if the file grows.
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
}
#endif
