#if os(macOS)
import Darwin
import Foundation
import zlib

/// Reads the central directory directly so entry names are never interpreted
/// as command-line wildcard patterns or split at newlines by an external tool.
nonisolated struct ZipArchiveReader {
    struct Entry {
        let name: String
        let rawName: Data
        let isDirectory: Bool
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt64
        let size: UInt64
        let localOffset: UInt64
    }

    static let maxEntries = 50_000
    static let maxCentralDirectoryBytes = 32 * 1024 * 1024
    static let maxEntryBytes: UInt64 = 512 * 1024 * 1024
    static let maxExtractedBytes: UInt64 = 1024 * 1024 * 1024
    static let maxPreviewBytes: UInt64 = 32 * 1024 * 1024
    private static let chunkSize = 64 * 1024

    private let handle: FileHandle
    private let centralOffset: UInt64
    private let deadline: ContinuousClock.Instant
    private let quarantine: Data?
    let entries: [Entry]

    init(url: URL, deadline operationDeadline: ContinuousClock.Instant? = nil,
         progress: Progress? = nil) throws {
        deadline = operationDeadline ?? ContinuousClock.now.advanced(by: .seconds(60))
        try Self.validateDeadline(deadline: deadline, progress: progress)
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ZipArchiveBrowserError.invalidArchive(url) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 22 else {
            throw ZipArchiveBrowserError.invalidArchive(url)
        }
        try Self.validateDeadline(deadline: deadline, progress: progress)
        let quarantineSize = fgetxattr(fd, "com.apple.quarantine", nil, 0, 0, 0)
        if quarantineSize > 0 {
            guard quarantineSize <= 64 * 1024 else { throw ZipArchiveBrowserError.limitExceeded }
            var value = Data(count: quarantineSize)
            guard value.withUnsafeMutableBytes({ fgetxattr(fd, "com.apple.quarantine", $0.baseAddress, quarantineSize, 0, 0) }) == quarantineSize else {
                throw ZipArchiveBrowserError.invalidArchive(url)
            }
            quarantine = value
        } else if quarantineSize < 0 && errno != ENOATTR && errno != ENOTSUP {
            throw ZipArchiveBrowserError.invalidArchive(url)
        } else {
            quarantine = nil
        }
        let fileSize = UInt64(info.st_size)
        let tailSize = Int(min(fileSize, 65_557))
        let tail = try Self.read(handle, at: fileSize - UInt64(tailSize), count: tailSize)
        try Self.validateDeadline(deadline: deadline, progress: progress)
        guard let eocd = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.u32($0) == 0x06054b50 && $0 + 22 + Int(tail.u16($0 + 20)) == tail.count
        }) else { throw ZipArchiveBrowserError.invalidArchive(url) }
        guard tail.u16(eocd + 4) == 0, tail.u16(eocd + 6) == 0,
              tail.u16(eocd + 8) == tail.u16(eocd + 10) else {
            throw ZipArchiveBrowserError.unsupportedFormat
        }
        let count = Int(tail.u16(eocd + 10))
        let centralSize = UInt64(tail.u32(eocd + 12))
        centralOffset = UInt64(tail.u32(eocd + 16))
        // ZIP64, split archives and self-extracting offset conventions are outside this reader's format contract.
        guard count < 0xffff, centralSize < 0xffff_ffff, centralOffset < 0xffff_ffff else {
            throw ZipArchiveBrowserError.unsupportedFormat
        }
        guard count <= Self.maxEntries, centralSize <= Self.maxCentralDirectoryBytes else {
            throw ZipArchiveBrowserError.limitExceeded
        }
        let eocdOffset = fileSize - UInt64(tailSize) + UInt64(eocd)
        guard centralOffset + centralSize == eocdOffset else { throw ZipArchiveBrowserError.invalidArchive(url) }
        let central = try Self.read(handle, at: centralOffset, count: Int(centralSize))
        try Self.validateDeadline(deadline: deadline, progress: progress)
        var result: [Entry] = []
        var entriesByPath: [String: Bool] = [:]
        var offset = 0
        for _ in 0..<count {
            try Self.validateDeadline(deadline: deadline, progress: progress)
            guard central.count - offset >= 46, central.u32(offset) == 0x02014b50 else {
                throw ZipArchiveBrowserError.invalidArchive(url)
            }
            let flags = central.u16(offset + 8)
            let method = central.u16(offset + 10)
            let compressed = UInt64(central.u32(offset + 20))
            let size = UInt64(central.u32(offset + 24))
            let nameLength = Int(central.u16(offset + 28))
            let extraLength = Int(central.u16(offset + 30))
            let commentLength = Int(central.u16(offset + 32))
            let localOffset = UInt64(central.u32(offset + 42))
            let next = offset + 46 + nameLength + extraLength + commentLength
            guard nameLength > 0, next <= central.count, central.u16(offset + 34) == 0,
                  compressed < 0xffff_ffff, size < 0xffff_ffff, localOffset < 0xffff_ffff else {
                throw ZipArchiveBrowserError.unsupportedFormat
            }
            let rawName = central.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            guard let name = Self.decodeName(rawName, flags: flags) else {
                throw ZipArchiveBrowserError.invalidEntry("Invalid filename encoding")
            }
            let isDirectory = name.hasSuffix("/")
            let path = try ZipArchiveBrowser.validatedPath(name, directory: isDirectory)
            let external = central.u32(offset + 38)
            let creator = central[offset + 5]
            let unixType = UInt16(external >> 16) & S_IFMT
            // Never materialize archive symlinks or special filesystem nodes. The DOS directory bit
            // must also agree with the path shape if supplied.
            if (creator == 3 || creator == 19) && unixType != 0 && unixType != (isDirectory ? S_IFDIR : S_IFREG) {
                throw ZipArchiveBrowserError.invalidEntry(path)
            }
            if external & 0x10 != 0 && !isDirectory { throw ZipArchiveBrowserError.invalidEntry(path) }
            guard entriesByPath.updateValue(isDirectory, forKey: path) == nil else {
                throw ZipArchiveBrowserError.invalidEntry(path)
            }
            guard flags & 0x2041 == 0, method == 0 || method == 8,
                  !isDirectory || (size == 0 && (method == 8 || compressed == 0)),
                  localOffset < centralOffset else { throw ZipArchiveBrowserError.unsupportedFormat }
            result.append(Entry(name: path, rawName: rawName, isDirectory: isDirectory,
                                flags: flags, method: method, crc: central.u32(offset + 16),
                                compressedSize: compressed, size: size, localOffset: localOffset))
            offset = next
        }
        guard offset == central.count else { throw ZipArchiveBrowserError.invalidArchive(url) }
        // A file may not also be an ancestor of another file.
        for entry in result {
            try Self.validateDeadline(deadline: deadline, progress: progress)
            var parent = entry.name
            while let separator = parent.lastIndex(of: "/") {
                try Self.validateDeadline(deadline: deadline, progress: progress)
                parent = String(parent[..<separator])
                if entriesByPath[parent] == false { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
            }
        }
        try Self.validateDeadline(deadline: deadline, progress: progress)
        entries = result
    }

    func write(_ entry: Entry, to url: URL, remainingBudget: inout UInt64, progress: Progress? = nil) throws {
        try checkDeadline(progress)
        guard !entry.isDirectory, entry.size <= Self.maxEntryBytes, entry.size <= remainingBudget else {
            throw ZipArchiveBrowserError.limitExceeded
        }
        // The same central-directory name, method and flags must appear in the local header.
        // This rules out contradictory header paths even though data is written by our own writer.
        guard entry.localOffset + 30 <= centralOffset else { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
        let local = try Self.read(handle, at: entry.localOffset, count: 30)
        guard local.u32(0) == 0x04034b50, local.u16(6) == entry.flags,
              local.u16(8) == entry.method, Int(local.u16(26)) == entry.rawName.count else {
            throw ZipArchiveBrowserError.invalidEntry(entry.name)
        }
        let dataOffset = entry.localOffset + 30 + UInt64(local.u16(26)) + UInt64(local.u16(28))
        guard dataOffset + entry.compressedSize <= centralOffset,
              try Self.read(handle, at: entry.localOffset + 30, count: entry.rawName.count) == entry.rawName else {
            throw ZipArchiveBrowserError.invalidEntry(entry.name)
        }
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        try handle.seek(toOffset: dataOffset)
        var crc = crc32(0, nil, 0)
        var written: UInt64 = 0
        func emit(_ data: Data) throws {
            try checkDeadline(progress)
            let count = UInt64(data.count)
            guard count <= entry.size - written, count <= remainingBudget else {
                throw ZipArchiveBrowserError.limitExceeded
            }
            try output.write(contentsOf: data)
            crc = data.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
            written += count
            remainingBudget -= count
            progress?.completedUnitCount += Int64(count)
        }
        var compressedRemaining = entry.compressedSize
        if entry.method == 0 {
            guard entry.compressedSize == entry.size else { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
            while compressedRemaining > 0 {
                try checkDeadline(progress)
                let data = try Self.read(handle, count: Int(min(UInt64(Self.chunkSize), compressedRemaining)))
                compressedRemaining -= UInt64(data.count)
                try emit(data)
            }
        } else {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw ZipArchiveBrowserError.unsupportedFormat
            }
            defer { inflateEnd(&stream) }
            var finished = false
            var buffer = Data(count: Self.chunkSize)
            while !finished {
                try checkDeadline(progress)
                let data = try Self.read(handle, count: Int(min(UInt64(Self.chunkSize), compressedRemaining)))
                compressedRemaining -= UInt64(data.count)
                try data.withUnsafeBytes { input in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(data.count)
                    repeat {
                        try checkDeadline(progress)
                        let status = buffer.withUnsafeMutableBytes { bytes in
                            stream.next_out = bytes.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(Self.chunkSize)
                            return inflate(&stream, Z_NO_FLUSH)
                        }
                        let produced = Self.chunkSize - Int(stream.avail_out)
                        if produced > 0 { try emit(buffer.prefix(produced)) }
                        if status == Z_STREAM_END {
                            guard stream.avail_in == 0, compressedRemaining == 0 else {
                                throw ZipArchiveBrowserError.invalidEntry(entry.name)
                            }
                            finished = true
                            break
                        }
                        if status == Z_BUF_ERROR && produced == 0 && stream.avail_in == 0 { break }
                        guard status == Z_OK, produced > 0 || stream.avail_in == 0 else {
                            throw ZipArchiveBrowserError.invalidEntry(entry.name)
                        }
                    } while stream.avail_in > 0 || stream.avail_out == 0
                }
                if !finished && compressedRemaining == 0 { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
            }
        }
        guard written == entry.size, crc == entry.crc else { throw ZipArchiveBrowserError.invalidEntry(entry.name) }
        try applyQuarantine(to: url)
        try output.synchronize()
        try output.close()
    }

    func applyQuarantine(to url: URL) throws {
        guard let quarantine else { return }
        guard quarantine.withUnsafeBytes({ setxattr(url.path, "com.apple.quarantine", $0.baseAddress, quarantine.count, 0, XATTR_NOFOLLOW) }) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func checkDeadline(_ progress: Progress?) throws {
        try Self.validateDeadline(deadline: deadline, progress: progress)
    }

    private static func validateDeadline(deadline: ContinuousClock.Instant, progress: Progress?) throws {
        if progress?.isCancelled == true || Task.isCancelled { throw SafeFileCopierError.cancelled }
        guard ContinuousClock.now < deadline else { throw ZipArchiveBrowserError.limitExceeded }
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try read(handle, count: count)
    }

    private static func read(_ handle: FileHandle, count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw ZipArchiveBrowserError.unsupportedFormat
        }
        return data
    }

    private static func decodeName(_ data: Data, flags: UInt16) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if flags & 0x0800 != 0 { return nil }
        return String(data: data, encoding: String.Encoding(rawValue: 0x80000400)) // DOS Latin US (CP437)
    }
}

private nonisolated extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}
#endif
