#if os(macOS)
import Foundation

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
              trustStore.isTrusted(repository), trustStore.isStatusEnabled(for: repository) else { return nil }
        var arguments = ["status", "--porcelain=v2", "-b", "-z", "--untracked-files=normal", "--ignored=no", "--ignore-submodules=all"]
        let canonicalScope = directory.standardizedFileURL.resolvingSymlinksInPath()
        if canonicalScope.path != repository.root.path {
            arguments += ["--", canonicalScope.path]
        }
        guard let data = runGitData(arguments: arguments, repository: repository,
                                    cancellation: cancellation, trustStore: trustStore) else { return nil }
        guard cancellation?.isCancelled != true,
              let current = GitRepositoryIdentity.discover(near: directory),
              trustStore.isTrusted(current), current == repository,
              trustStore.isStatusEnabled(for: current) else { return nil }
        return parsePorcelainV2(data: data, root: repository.root,
                                lookupDirectory: directory.standardizedFileURL,
                                canonicalLookupDirectory: canonicalScope)
    }

    // MARK: - Parsing

    /// Split a NUL-terminated entry stream into its individual records.
    ///
    /// `git status --porcelain=v2 -z` terminates every record with NUL,
    /// including the four `# branch.*` header lines. Renamed/copied
    /// entries (prefix `2`) carry an extra NUL-terminated original path
    /// immediately after the main record; the parser reattaches it
    /// while walking the token stream.
    nonisolated private static func parsePorcelainV2(
        data: Data, root: URL, lookupDirectory: URL, canonicalLookupDirectory: URL
    ) -> GitRepositoryStatus {
        // Split on NUL. `Data.split(separator:)` keeps empty trailing
        // chunks; that's fine — we'll skip them during iteration.
        var tokens: [Substring] = []
        if let text = String(data: data, encoding: .utf8) {
            tokens = text.split(separator: "\0", omittingEmptySubsequences: false)
        }

        var branch: String?
        var detachedSHA: String?
        var fileStatus: [String: GitFileStatus] = [:]

        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            defer { index += 1 }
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
                if let entry = parseOrdinaryChange(token, root: root) {
                    fileStatus[entry.key] = entry.status
                }
            } else if token.hasPrefix("2 ") {
                // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X<score>> <path>
                // followed by an extra NUL-terminated <origPath> token.
                let entry = parseRenameChange(token, root: root)
                index += 1  // consume the orig-path token regardless
                if let entry {
                    fileStatus[entry.key] = entry.status
                }
            } else if token.hasPrefix("u ") {
                if let entry = parseUnmerged(token, root: root) {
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

    /// Parse `1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>`.
    /// `XY` is two chars: index status + worktree status. We collapse
    /// them into the single status displayed in the badge column.
    nonisolated private static func parseOrdinaryChange(_ token: Substring, root: URL) -> ParsedEntry? {
        // Drop the leading "1 " then split off the 7 fixed fields. The
        // path is the remainder and may contain spaces, so we cannot
        // use a plain whitespace split for the whole token.
        let body = token.dropFirst(2)
        // Find the 8th space — fields are: XY sub mH mI mW hH hI path
        var spacesSeen = 0
        var pathStart: Substring.Index?
        for index in body.indices {
            if body[index] == " " {
                spacesSeen += 1
                if spacesSeen == 7 {
                    pathStart = body.index(after: index)
                    break
                }
            }
        }
        guard let pathStart else { return nil }

        let xy = body.prefix(2)
        let path = body[pathStart...]
        guard let status = statusFromXY(xy) else { return nil }
        return ParsedEntry(key: pathKey(root: root, relative: String(path)), status: status)
    }

    /// Parse `2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X<score>> <path>`.
    /// One extra field (the rename score, e.g. `R100`) before the path.
    nonisolated private static func parseRenameChange(_ token: Substring, root: URL) -> ParsedEntry? {
        let body = token.dropFirst(2)
        var spacesSeen = 0
        var pathStart: Substring.Index?
        for index in body.indices {
            if body[index] == " " {
                spacesSeen += 1
                if spacesSeen == 8 {
                    pathStart = body.index(after: index)
                    break
                }
            }
        }
        guard let pathStart else { return nil }

        let xy = body.prefix(2)
        let path = body[pathStart...]
        let status = statusFromXY(xy) ?? .renamed
        return ParsedEntry(key: pathKey(root: root, relative: String(path)), status: status)
    }

    /// Parse `u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>`.
    /// All unmerged entries collapse to `.conflicted` regardless of XY.
    nonisolated private static func parseUnmerged(_ token: Substring, root: URL) -> ParsedEntry? {
        let body = token.dropFirst(2)
        var spacesSeen = 0
        var pathStart: Substring.Index?
        for index in body.indices {
            if body[index] == " " {
                spacesSeen += 1
                if spacesSeen == 9 {
                    pathStart = body.index(after: index)
                    break
                }
            }
        }
        guard let pathStart else { return nil }
        let path = body[pathStart...]
        return ParsedEntry(key: pathKey(root: root, relative: String(path)), status: .conflicted)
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

        // Watchdog: a git that never returns (repository on a dead
        // NFS/SMB mount, broken fsmonitor hook) would otherwise
        // pin this worker thread forever — and each navigation
        // spawns a fresh worker, so hung mounts leak threads until
        // the GCD pool (~64) is exhausted and every background
        // task in the app stalls. SIGTERM first, SIGKILL if git
        // ignores it.
        let timeout: TimeInterval = 30
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

        // Drain stdout while the process runs to avoid deadlocking
        // on the pipe buffer for large status output.
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        guard process.terminationStatus == 0 else { return nil }
        return data
    }
}

#endif
