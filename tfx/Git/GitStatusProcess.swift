#if os(macOS)
import Darwin
import Foundation

/// Owns one spawned process and its stdout. Only the owning worker observes
/// and reaps the child. Its PID remains reserved until group cleanup finishes.
nonisolated final class GitStatusProcess {
    private let pid: pid_t
    private let stdout: FileHandle
    private var finished = false

    private init(pid: pid_t, stdout: FileHandle) {
        self.pid = pid
        self.stdout = stdout
    }

    deinit {
        finish()
    }

    static func start(
        executable: URL, arguments: [String], environment: [String: String], directory: URL
    ) throws -> GitStatusProcess {
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        defer { try? writer.close() }

        // Avoid aliasing standard streams if a parent descriptor was closed.
        guard reader.fileDescriptor > STDERR_FILENO, writer.fileDescriptor > STDERR_FILENO else {
            throw POSIXError(.EBADF)
        }

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }

        try check(posix_spawn_file_actions_adddup2(&actions, writer.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        try check(posix_spawn_file_actions_addclose(&actions, reader.fileDescriptor))
        try check(posix_spawn_file_actions_addclose(&actions, writer.fileDescriptor))
        if #available(macOS 26.0, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, directory.path))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, directory.path))
        }

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }

        // Use a separate process group from the instant the child is spawned.
        // Do not inherit unrelated open descriptors or ignored signal handlers.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT |
            POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        sigfillset(&mask)
        sigdelset(&mask, SIGKILL)
        sigdelset(&mask, SIGSTOP)
        try check(posix_spawnattr_setsigdefault(&attributes, &mask))

        var argv = try cStrings([executable.path] + arguments)
        defer { argv.forEach { free($0) } }
        var envp = try cStrings(environment.keys.sorted().map { "\($0)=\(environment[$0]!)" })
        defer { envp.forEach { free($0) } }

        var child: pid_t = 0
        try check(posix_spawn(&child, executable.path, &actions, &attributes, &argv, &envp))
        return GitStatusProcess(pid: child, stdout: reader)
    }

    /// Read within the byte/record budget and observe the exit without reaping.
    /// Finish always signals the process group before releasing the leader PID.
    func readOutput(deadline: DispatchTime, cancellation: GitStatusCancellation?) -> Data? {
        guard !finished else { return nil }
        defer { finish() }
        guard let data = GitStatusReader.readStatusOutput(from: stdout, deadline: deadline,
                                                          cancellation: cancellation) else { return nil }

        // EOF may arrive before Git exits. waitid(WNOWAIT) observes the exit
        // status without releasing the PID needed for descendant cleanup.
        while cancellation?.isCancelled != true, DispatchTime.now() < deadline {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 {
                if info.si_pid == pid {
                    guard info.si_code == CLD_EXITED, info.si_status == 0,
                          cancellation?.isCancelled != true, DispatchTime.now() < deadline else { return nil }
                    return data
                }
            } else if errno != EINTR {
                return nil
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return nil
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        try? stdout.close()

        // If the leader is still our waitable child, its PID cannot have been
        // recycled. Signal its group once, including on a successful exit.
        // Never schedule a delayed kill using an already-released PID.
        var info = siginfo_t()
        var result: Int32
        repeat {
            result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        } while result == -1 && errno == EINTR

        guard result == 0 else { return }
        kill(-pid, SIGKILL)

        let child = pid
        var status: Int32 = 0
        repeat {
            result = waitpid(child, &status, WNOHANG)
        } while result == -1 && errno == EINTR

        // Reaping a killed child may have to wait for the kernel. Do that off
        // the status worker so cancellation and timeouts remain bounded.
        if result == 0 {
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            }
        }
    }

    private static func check(_ error: Int32) throws {
        guard error == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }

    private static func cStrings(_ strings: [String]) throws -> [UnsafeMutablePointer<CChar>?] {
        var result: [UnsafeMutablePointer<CChar>?] = []
        for string in strings {
            guard !string.utf8.contains(0), let pointer = strdup(string) else {
                result.forEach { free($0) }
                throw POSIXError(.EINVAL)
            }
            result.append(pointer)
        }
        result.append(nil)
        return result
    }
}
#endif
