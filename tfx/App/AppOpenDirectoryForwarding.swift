#if os(macOS)
import AppKit
import Darwin
import Foundation
import Security

/// A terminal receives a capability for its own host instance. A new
/// launch forwards a folder only after authenticating that local peer.
@MainActor
enum AppOpenDirectoryForwarding {
    nonisolated static let hostPIDEnvironmentKey = "TFX_PID"
    nonisolated static let socketEnvironmentKey = "TFX_HOST_SOCKET"
    nonisolated static let tokenEnvironmentKey = "TFX_HOST_TOKEN"
    private static var listener: Listener?

    static func startListening() {
        if listener == nil {
            listener = Listener { directory in
                Task { @MainActor in
                    AppOpenDirectoryRouter.shared.open([directory])
                }
            }
        }
    }

    static func stopListening() {
        listener?.stop()
        listener = nil
    }

    static func terminalEnvironment() -> [String: String] {
        startListening()
        var environment = [hostPIDEnvironmentKey: String(getpid())]
        if let listener {
            environment[socketEnvironmentKey] = listener.socketPath
            environment[tokenEnvironmentKey] = listener.token
        }
        return environment
    }

    /// Returns true only when the addressed host acknowledges a valid
    /// request. Stale or incomplete inherited environments fall back
    /// to normal launch.
    static func forwardToHost(
        _ directory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let rawPID = environment[hostPIDEnvironmentKey],
              let pid = pid_t(rawPID), pid > 0, pid != getpid(),
              let host = NSRunningApplication(processIdentifier: pid),
              !host.isTerminated,
              host.bundleIdentifier == Bundle.main.bundleIdentifier,
              let socketPath = environment[socketEnvironmentKey],
              let token = environment[tokenEnvironmentKey] else { return false }
        return sendRequest(directory: directory, to: socketPath, token: token, hostPID: pid)
    }

    nonisolated static func sendRequest(directory: URL, to socketPath: String, token: String, hostPID: pid_t) -> Bool {
        guard let request = requestData(directory: directory, token: token),
              let fd = LocalSocket.make() else { return false }
        defer { Darwin.close(fd) }

        let deadline = DispatchTime.now() + .seconds(2)
        guard LocalSocket.connect(fd, to: socketPath, deadline: deadline),
              LocalSocket.isSameUser(fd),
              LocalSocket.peerPID(fd) == hostPID,
              LocalSocket.write(request, to: fd, deadline: deadline),
              shutdown(fd, SHUT_WR) == 0 else { return false }
        return LocalSocket.read(from: fd, maxBytes: 1, deadline: deadline) == Data([1])
    }

    // A request consists of a fixed-size, 256-bit random token followed
    // by the UTF-8 directory path. EOF terminates the single request.
    nonisolated static let tokenLength = 64
    nonisolated static let maxPathBytes = 4_096
    nonisolated static let maxRequestBytes = tokenLength + maxPathBytes

    nonisolated static func requestData(directory: URL, token: String) -> Data? {
        guard directory.isFileURL, isValidToken(token),
              let path = directory.path(percentEncoded: true).removingPercentEncoding,
              path.hasPrefix("/"), !path.utf8.contains(0),
              path.utf8.count <= maxPathBytes else { return nil }
        return Data(token.utf8) + Data(path.utf8)
    }

    nonisolated static func requestedDirectory(from data: Data, token: String) -> URL? {
        guard isValidToken(token),
              data.count > tokenLength, data.count <= maxRequestBytes else { return nil }
        let difference = zip(data.prefix(tokenLength), token.utf8)
            .reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        guard difference == 0,
              let path = String(data: data.dropFirst(tokenLength), encoding: .utf8),
              path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    nonisolated private static func isValidToken(_ token: String) -> Bool {
        token.utf8.count == tokenLength && token.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    nonisolated private final class Listener: Sendable {
        let token: String
        let socketPath: String
        private let directoryPath: String
        private let source: DispatchSourceRead

        init?(onDirectory: @escaping @Sendable (URL) -> Void) {
            var randomBytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes) == errSecSuccess
            else { return nil }
            token = randomBytes.map { String(format: "%02x", $0) }.joined()

            // mkdtemp atomically creates a unique owner-only directory.
            var template = Array("/tmp/tfx-open.XXXXXXXX".utf8CString)
            guard mkdtemp(&template) != nil else { return nil }
            directoryPath = String(cString: template)
            socketPath = directoryPath + "/socket"
            guard let fd = LocalSocket.make() else {
                rmdir(directoryPath)
                return nil
            }
            guard LocalSocket.bind(fd, to: socketPath),
                  chmod(socketPath, S_IRUSR | S_IWUSR) == 0,
                  listen(fd, 8) == 0 else {
                Darwin.close(fd)
                unlink(socketPath)
                rmdir(directoryPath)
                return nil
            }

            let queue = DispatchQueue(label: "org.spumoni.tfx.open-directory")
            source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setCancelHandler { Darwin.close(fd) }
            source.setEventHandler { [token] in
                // Each client gets at most a bounded request and one
                // second, including partial writes and slow senders.
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                defer { Darwin.close(client) }
                let deadline = DispatchTime.now() + .seconds(1)
                guard LocalSocket.configure(client),
                      LocalSocket.isSameUser(client),
                      let data = LocalSocket.read(from: client, maxBytes: maxRequestBytes, deadline: deadline),
                      let directory = requestedDirectory(from: data, token: token) else { return }
                onDirectory(directory)
                _ = LocalSocket.write(Data([1]), to: client, deadline: deadline)
            }
            source.resume()
        }

        func stop() {
            source.cancel()
            unlink(socketPath)
            rmdir(directoryPath)
        }
    }
}

nonisolated private enum LocalSocket {
    static func make() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard configure(fd) else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func configure(_ fd: Int32) -> Bool {
        var enabled: Int32 = 1
        return fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
            && fcntl(fd, F_SETFL, O_NONBLOCK) == 0
            && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func isSameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 ? pid : nil
    }

    private static func withAddress(_ path: String, _ action: (UnsafePointer<sockaddr>, socklen_t) -> Bool) -> Bool {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, !bytes.contains(0),
              bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                action($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func bind(_ fd: Int32, to path: String) -> Bool {
        withAddress(path) { Darwin.bind(fd, $0, $1) == 0 }
    }

    static func connect(_ fd: Int32, to path: String, deadline: DispatchTime) -> Bool {
        withAddress(path) {
            if Darwin.connect(fd, $0, $1) == 0 { return true }
            guard errno == EINPROGRESS, wait(fd, events: Int16(POLLOUT), deadline: deadline) else { return false }
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0
        }
    }

    private static func wait(_ fd: Int32, events: Int16, deadline: DispatchTime) -> Bool {
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { return false }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            let result = poll(&descriptor, 1, Int32(remaining / 1_000_000 + 1))
            if result > 0 {
                return descriptor.revents & (events | Int16(POLLHUP)) != 0
            }
            if result == 0 || errno != EINTR { return false }
        }
    }

    static func write(_ data: Data, to fd: Int32, deadline: DispatchTime) -> Bool {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                guard wait(fd, events: Int16(POLLOUT), deadline: deadline) else { return false }
                let count = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if count > 0 {
                    offset += count
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    return false
                }
            }
            return true
        }
    }

    static func read(from fd: Int32, maxBytes: Int, deadline: DispatchTime) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while wait(fd, events: Int16(POLLIN), deadline: deadline) {
            let count = Darwin.read(fd, &buffer, min(buffer.count, maxBytes - data.count + 1))
            if count == 0 { return data }
            if count > 0 {
                guard count <= maxBytes - data.count else { return nil }
                data.append(contentsOf: buffer.prefix(count))
            } else if errno != EINTR && errno != EAGAIN {
                return nil
            }
        }
        return nil
    }
}
#endif
