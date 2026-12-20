#if os(macOS)
import Foundation
import Darwin

/// Cancellation handle for an in-flight Git status read. Mirrors the
/// pattern used by `DirectoryLoadCancellation`: callers flip
/// `isCancelled` to signal that the in-flight result should be
/// discarded; the worker checks it before publishing.
final class GitStatusCancellation: @unchecked Sendable {
    private let _cancelled = NSLock()
    nonisolated(unsafe) private var _isCancelled = false

    nonisolated var isCancelled: Bool {
        _cancelled.lock()
        defer { _cancelled.unlock() }
        return _isCancelled
    }

    nonisolated func cancel() {
        _cancelled.lock()
        _isCancelled = true
        _cancelled.unlock()
    }
}

/// Background-friendly Git status reader. Repository discovery and the trust
/// decision both happen before a Git subprocess is launched.
enum GitStatusReader {
    nonisolated static func workTreeRoot(near directory: URL) -> URL? {
        GitRepositoryIdentity.discover(near: directory)?.root
    }

    /// Read repository status for the work tree rooted at `root`.
    /// Returns nil if `git` is not installed, the directory is no longer
    /// a Git working copy, or the read was cancelled.
    ///
    /// `scope` limits the status walk to one subtree via a pathspec.
    /// Row badges only ever need entries under the pane's current
    /// directory, and scoping lets git skip scanning the rest of the
    /// work tree — the difference between milliseconds and seconds on
    /// large monorepos. The `# branch.*` headers are emitted regardless
    /// of pathspec, so the branch indicator is unaffected. Pass nil for
    /// a full-tree status.
    ///
    /// Note: ignored entries are *not* requested (`--ignored=no`) to
    /// keep the call cheap on large repos. The current product decision
    /// is to not surface ignored badges; revisit this when adding that.
    nonisolated static func readStatus(
        root: URL,
        scope: URL? = nil,
        cancellation: GitStatusCancellation? = nil,
        trustStore: GitRepositoryTrustStore = .shared
    ) -> GitRepositoryStatus? {
        if cancellation?.isCancelled == true { return nil }
        let directory = scope ?? root
        guard let repository = GitRepositoryIdentity.discover(near: directory),
              repository.root.path == root.standardizedFileURL.resolvingSymlinksInPath().path,
              trustStore.isTrusted(repository) else { return nil }
        var arguments = ["status", "--porcelain=v2", "-b", "-z", "--untracked-files=normal", "--ignored=no", "--ignore-submodules=all"]
        let canonicalScope = directory.standardizedFileURL.resolvingSymlinksInPath()
        if canonicalScope.path != repository.root.path {
            arguments += ["--", canonicalScope.path]
        }
        guard let data = runGitData(arguments: arguments, repository: repository,
                                    cancellation: cancellation, trustStore: trustStore) else { return nil }
        guard cancellation?.isCancelled != true,
              let current = GitRepositoryIdentity.discover(near: directory),
              trustStore.isTrusted(current), current == repository else { return nil }
        return parsePorcelainV2(data: data, root: repository.root,
                                lookupDirectory: directory.standardizedFileURL,
                                canonicalLookupDirectory: canonicalScope, cancellation: cancellation)
    }

    // MARK: - Parsing

    /// Walk a NUL-terminated entry stream one record at a time.
    ///
    /// `git status --porcelain=v2 -z` terminates every record with NUL,
    /// including the four `# branch.*` header lines. Renamed/copied
    /// entries (prefix `2`) carry an extra NUL-terminated original path
    /// immediately after the main record, which the parser skips.
    nonisolated static func parsePorcelainV2(
        data: Data, root: URL, lookupDirectory: URL, canonicalLookupDirectory: URL,
        cancellation: GitStatusCancellation? = nil
    ) -> GitRepositoryStatus? {
        guard cancellation?.isCancelled != true else { return nil }
        // Validate UTF-8 once and retain only the current record while walking.
        let text = String(data: data, encoding: .utf8) ?? ""
        var branch: String?
        var detachedSHA: String?
        var fileStatus: [String: GitFileStatus] = [:]

        var remaining = text[...]
        var skipsOriginalPath = false
        while !remaining.isEmpty {
            guard cancellation?.isCancelled != true else { return nil }
            let end = remaining.firstIndex(of: "\0") ?? remaining.endIndex
            let token = remaining[..<end]
            remaining = end == remaining.endIndex ? "" : remaining[remaining.index(after: end)...]
            if skipsOriginalPath {
                skipsOriginalPath = false
                continue
            }
            if token.isEmpty { continue }

            if token.hasPrefix("# branch.head ") {
                let value = String(token.dropFirst("# branch.head ".count))
                if value != "(detached)" {
                    branch = value
                }
            } else if token.hasPrefix("# branch.oid ") {
                let value = String(token.dropFirst("# branch.oid ".count))
                detachedSHA = String(value.prefix(7))
            } else if token.hasPrefix("# ") {
                // Other header lines we don't currently surface.
                continue
            } else if token.hasPrefix("1 ") {
                // 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
                if let entry = parseChange(token, root: root, fieldCount: 7) {
                    fileStatus[entry.key] = entry.status
                }
            } else if token.hasPrefix("2 ") {
                // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X<score>> <path>
                // followed by an extra NUL-terminated <origPath> token.
                let entry = parseChange(token, root: root, fieldCount: 8)
                skipsOriginalPath = true
                if let entry {
                    fileStatus[entry.key] = entry.status
                }
            } else if token.hasPrefix("u ") {
                if let entry = parseChange(token, root: root, fieldCount: 9) {
                    fileStatus[entry.key] = entry.status
                }
            } else if token.hasPrefix("? ") {
                let path = String(token.dropFirst(2))
                fileStatus[pathKey(root: root, relative: path)] = .untracked
            } else if token.hasPrefix("! ") {
                let path = String(token.dropFirst(2))
                fileStatus[pathKey(root: root, relative: path)] = .ignored
            }
        }

        // If branch.head was "(detached)", `branch` stays nil and the
        // detached-HEAD short SHA carries the display label.
        guard cancellation?.isCancelled != true else { return nil }
        return GitRepositoryStatus(
            workTreeRoot: root,
            lookupDirectory: GitRepositoryStatus.normalize(lookupDirectory.path),
            canonicalLookupDirectory: GitRepositoryStatus.normalize(canonicalLookupDirectory.path),
            branch: branch,
            detachedHeadShortSHA: branch == nil ? detachedSHA : nil,
            fileStatus: fileStatus
        )
    }

    private struct ParsedEntry {
        let key: String
        let status: GitFileStatus
    }

    /// Fixed metadata fields precede a path that can itself contain spaces.
    nonisolated private static func parseChange(
        _ token: Substring, root: URL, fieldCount: Int
    ) -> ParsedEntry? {
        let body = token.dropFirst(2)
        var path = body
        for _ in 0..<fieldCount {
            guard let space = path.firstIndex(of: " ") else { return nil }
            path = path[path.index(after: space)...]
        }
        let status: GitFileStatus
        if fieldCount == 9 {
            status = .conflicted
        } else if fieldCount == 8 {
            status = statusFromXY(body.prefix(2)) ?? .renamed
        } else {
            guard let parsed = statusFromXY(body.prefix(2)) else { return nil }
            status = parsed
        }
        return ParsedEntry(key: pathKey(root: root, relative: String(path)), status: status)
    }

    /// Reduce the two-character XY code from porcelain=v2 into the
    /// single status we display. `.` means "no change for this side".
    /// Index changes (X) and worktree changes (Y) both surface; if
    /// both are set we keep the more noteworthy one.
    nonisolated private static func statusFromXY(_ xy: Substring) -> GitFileStatus? {
        guard xy.count == 2, let first = xy.first, let last = xy.last else { return nil }
        let staged = statusFromCode(first)
        let worktree = statusFromCode(last)
        return GitFileStatus.combine(staged, worktree)
    }

    nonisolated private static func statusFromCode(_ char: Character) -> GitFileStatus? {
        switch char {
        case ".":      return nil
        case "M", "T": return .modified  // T = type change, still "modified" to the user
        case "A":      return .added
        case "D":      return .deleted
        case "R", "C": return .renamed
        case "U":      return .conflicted
        case "?":      return .untracked
        case "!":      return .ignored
        default:       return nil
        }
    }

    /// Compose the lookup key (absolute POSIX path with no trailing
    /// slash) for a path that `git status` printed relative to `root`.
    /// `GitRepositoryStatus.normalize` strips any trailing slash that
    /// Git emits for untracked directories so the same key matches
    /// regardless of whether `FileItem.url` carries a trailing slash.
    nonisolated private static func pathKey(root: URL, relative: String) -> String {
        let absolute = root.appendingPathComponent(relative).standardizedFileURL.path
        return GitRepositoryStatus.normalize(absolute)
    }

    // MARK: - Process invocation

    nonisolated private static func runGitData(
        arguments: [String], repository: GitRepositoryIdentity,
        cancellation: GitStatusCancellation?, trustStore: GitRepositoryTrustStore
    ) -> Data? {
        guard let gitDirectory = repository.gitDirectory,
              let commonDirectory = repository.commonDirectory else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // Browsing should not launch a configured filesystem monitor or hooks.
        // Other repository settings (including filters) still require trust.
        process.arguments = [
            "--git-dir=\(gitDirectory.path)",
            "--work-tree=\(repository.root.path)",
            "-c", "core.fsmonitor=false",
            "-c", "core.hooksPath=/dev/null",
            "-c", "submodule.recurse=false"
        ] + arguments
        process.currentDirectoryURL = repository.root

        // Inherit a minimal, deterministic environment. Avoid pulling
        // in the user's full env (locale, GIT_*, etc.) so output stays
        // parseable. PATH is still useful for `git`'s own helper
        // binaries.
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            key == "PATH" || key == "HOME" || key.hasPrefix("XPC_")
        }
        env["GIT_COMMON_DIR"] = commonDirectory.path
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_LITERAL_PATHSPECS"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        env["GIT_OPTIONAL_LOCKS"] = "0"  // avoid touching .git/index.lock
        process.environment = env

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            guard cancellation?.isCancelled != true,
                  try trustStore.launch(process, for: repository) else { return nil }
        } catch {
            return nil
        }

        // The complete status is discarded on timeout, cancellation or overflow.
        // A configured helper can inherit stdout and keep the pipe open even
        // after Git exits, so neither reading nor waiting may block indefinitely.
        let deadline = DispatchTime.now() + .seconds(30)
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
        }
        guard let data = readStatusOutput(from: stdoutPipe.fileHandleForReading,
                                          deadline: deadline, cancellation: cancellation) else { return nil }
        // EOF alone does not guarantee that Git has exited. Check the same
        // deadline while waiting for its exit status.
        while process.isRunning {
            guard cancellation?.isCancelled != true, DispatchTime.now() < deadline else { return nil }
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard cancellation?.isCancelled != true, DispatchTime.now() < deadline,
              process.terminationStatus == 0 else { return nil }
        return data
    }

    /// Limit both the raw porcelain stream and its NUL-delimited records before
    /// creating strings, token arrays or dictionary entries in the parser.
    /// The descriptor belongs to the caller and must be a pipe's read endpoint.
    nonisolated static func readStatusOutput(
        from handle: FileHandle, deadline: DispatchTime,
        cancellation: GitStatusCancellation?, maxBytes: Int = 8 * 1024 * 1024,
        maxRecords: Int = 50_000
    ) -> Data? {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }

        var data = Data()
        var recordCount = 0
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while cancellation?.isCancelled != true {
            let now = DispatchTime.now()
            guard now < deadline else { return nil }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            // Poll in short intervals even when a writer is idle so cancellation
            // and deadline checks do not depend on the writer closing stdout.
            let result = poll(&descriptor, 1, Int32(min(50, remaining / 1_000_000 + 1)))
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0, descriptor.revents & Int16(POLLIN | POLLHUP) != 0 else { return nil }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 {
                guard cancellation?.isCancelled != true, DispatchTime.now() < deadline,
                      data.isEmpty || data.last == 0 else { return nil }
                return data
            }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return nil
            }
            guard count <= maxBytes - data.count else { return nil }
            let bytes = buffer.prefix(count)
            recordCount += bytes.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
            guard recordCount <= maxRecords else { return nil }
            data.append(contentsOf: bytes)
        }
        return nil
    }
}

#endif
