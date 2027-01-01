import Darwin
import Foundation

// MARK: - DiscordIPCError

public enum DiscordIPCError: Error, Sendable, Equatable {
    case socketNotFound
    case permissionDenied(Int32)
    case connectFailed(Int32)
    case handshakeFailed(String)
    case ioFailed(Int32)
    case disconnected
    case invalidFrame
}

// MARK: - DiscordIPCTransport

public protocol DiscordIPCTransport: Sendable {
    func connect(clientID: String) async throws
    func sendFrame(opcode: DiscordIPCOpcode, payload: Data) async throws
    func readFrame() async throws -> (opcode: DiscordIPCOpcode, payload: Data)
    func disconnect() async
}

// MARK: - UnixDiscordIPCTransport

/// POSIX Unix domain socket transport for Discord's local IPC endpoint
/// (`discord-ipc-0` through `discord-ipc-9`).
///
/// All descriptor operations run serially on a dedicated `DispatchQueue` so
/// blocking syscalls never stall Swift's cooperative thread pool.
public final class UnixDiscordIPCTransport: DiscordIPCTransport, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.cloudcauldron.bocan.discord-rpc")
    private let socketPathsProvider: @Sendable () -> [String]
    private let handshakeTimeout: TimeInterval
    private let responseTimeout: TimeInterval
    private var fd: Int32 = -1

    public init(
        socketPathsProvider: @escaping @Sendable () -> [String] = { UnixDiscordIPCTransport.candidateSocketPaths() },
        handshakeTimeout: TimeInterval = 2,
        responseTimeout: TimeInterval = 2
    ) {
        self.socketPathsProvider = socketPathsProvider
        self.handshakeTimeout = handshakeTimeout
        self.responseTimeout = responseTimeout
    }

    deinit {
        if self.fd >= 0 {
            Darwin.close(self.fd)
            self.fd = -1
        }
    }

    /// Returns deduplicated candidate socket paths under the current user's
    /// own Darwin temp directories. Shared world-writable locations such as
    /// `/tmp`, `TMP`, `TEMP`, and `XDG_RUNTIME_DIR` are intentionally excluded.
    public static func candidateSocketPaths(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = getuid()
    ) -> [String] {
        var directories: [String] = []
        var seen: Set<String> = []

        func addDir(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let normalized = trimmed.hasSuffix("/") && trimmed.count > 1
                ? String(trimmed.dropLast())
                : trimmed
            guard Self.isTrustedDirectory(normalized, uid: uid),
                  seen.insert(normalized).inserted else {
                return
            }
            directories.append(normalized)
        }

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        if len > 0, let terminator = buffer.firstIndex(of: 0) {
            let bytes = buffer[..<terminator].map { UInt8(bitPattern: $0) }
            if let path = String(bytes: bytes, encoding: .utf8) {
                addDir(path)
            }
        }

        addDir(environment["TMPDIR"])
        for discovered in Self.discoverDarwinUserTempDirectories(uid: uid) {
            addDir(discovered)
        }

        var paths: [String] = []
        for dir in directories {
            for index in 0 ..< 10 {
                paths.append("\(dir)/discord-ipc-\(index)")
            }
        }
        return paths
    }

    /// A candidate directory must exist, belong to the current user, and not
    /// be world-writable.
    static func isTrustedDirectory(_ path: String, uid: uid_t = getuid()) -> Bool {
        var info = stat()
        guard Darwin.lstat(path, &info) == 0 else { return false }
        return info.st_uid == uid
            && (info.st_mode & S_IFMT) == S_IFDIR
            && (info.st_mode & 0o002) == 0
    }

    /// A socket candidate must be a socket owned by the current user.
    static func isAcceptableSocket(_ info: stat, uid: uid_t = getuid()) -> Bool {
        (info.st_mode & S_IFMT) == S_IFSOCK && info.st_uid == uid
    }

    /// Scans `/private/var/folders/<bucket>/<hash>/T` for temp directories owned
    /// by the current user. Inside an App Sandbox, `TMPDIR` and `confstr` point
    /// inside the app container and this scan fails without file access.
    static func discoverDarwinUserTempDirectories(
        uid: uid_t = getuid(),
        root: String = "/private/var/folders"
    ) -> [String] {
        let fm = FileManager.default
        let buckets: [String]
        do {
            buckets = try fm.contentsOfDirectory(atPath: root).sorted()
        } catch {
            return []
        }

        var found: [String] = []
        for bucket in buckets {
            let bucketPath = "\(root)/\(bucket)"
            let hashes: [String]
            do {
                hashes = try fm.contentsOfDirectory(atPath: bucketPath).sorted()
            } catch {
                continue
            }
            for hash in hashes {
                let candidate = "\(bucketPath)/\(hash)/T"
                if Self.isTrustedDirectory(candidate, uid: uid) {
                    found.append(candidate)
                }
            }
        }
        return found
    }

    public func connect(clientID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.queue.async {
                do {
                    try self.connectSync(clientID: clientID)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func sendFrame(opcode: DiscordIPCOpcode, payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.queue.async {
                do {
                    try self.sendFrameSync(opcode: opcode, payload: payload)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func readFrame() async throws -> (opcode: DiscordIPCOpcode, payload: Data) {
        try await withCheckedThrowingContinuation { continuation in
            self.queue.async {
                do {
                    let frame = try self.readFrameSync()
                    continuation.resume(returning: frame)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func disconnect() async {
        await withCheckedContinuation { continuation in
            self.queue.async {
                self.closeSync()
                continuation.resume()
            }
        }
    }

    // MARK: - Queue-confined POSIX helpers

    private func connectSync(clientID: String) throws {
        self.closeSync()
        let candidates = self.socketPathsProvider()
        var lastError: DiscordIPCError = .socketNotFound
        var sawPermissionDenied: Int32?

        for path in candidates {
            let attempt = self.tryConnectCandidate(path: path, clientID: clientID)
            switch attempt {
            case .connected:
                return

            case let .permissionDenied(err):
                sawPermissionDenied = err

            case let .failed(err):
                lastError = .connectFailed(err)

            case let .handshakeFailed(message):
                lastError = .handshakeFailed(message)

            case .skip:
                continue
            }
        }

        if let perm = sawPermissionDenied {
            throw DiscordIPCError.permissionDenied(perm)
        }
        throw lastError
    }

    private enum ConnectAttempt {
        case connected
        case permissionDenied(Int32)
        case failed(Int32)
        case handshakeFailed(String)
        case skip
    }

    private func tryConnectCandidate(path: String, clientID: String) -> ConnectAttempt {
        var fileStat = stat()
        if Darwin.lstat(path, &fileStat) != 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .permissionDenied(err)
            }
            return err == ENOENT ? .skip : .failed(err)
        }
        guard Self.isAcceptableSocket(fileStat) else { return .skip }

        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return .failed(errno) }
        guard self.configureNoSigPipe(sock) else {
            let err = errno
            Darwin.close(sock)
            return .failed(err)
        }
        self.configureSocketTimeouts(sock, timeout: self.handshakeTimeout)

        guard let addr = Self.makeUnixAddress(path: path) else {
            Darwin.close(sock)
            return .skip
        }

        var mutableAddr = addr
        let connectResult = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connectResult == 0 {
            self.fd = sock
            return self.finishConnection(clientID: clientID)
        }

        let err = errno
        Darwin.close(sock)
        if err == EPERM || err == EACCES {
            return .permissionDenied(err)
        }
        return (err == ENOENT || err == ECONNREFUSED) ? .skip : .failed(err)
    }

    private func finishConnection(clientID: String) -> ConnectAttempt {
        do {
            try self.performHandshakeSync(clientID: clientID)
            self.configureSocketTimeouts(self.fd, timeout: self.responseTimeout)
            return .connected
        } catch {
            self.closeSync()
            if let ipcError = error as? DiscordIPCError {
                switch ipcError {
                case let .handshakeFailed(message):
                    return .handshakeFailed(message)

                case let .permissionDenied(err):
                    return .permissionDenied(err)

                default:
                    return .handshakeFailed(String(describing: ipcError))
                }
            }
            return .handshakeFailed(String(describing: error))
        }
    }

    private func configureNoSigPipe(_ sock: Int32) -> Bool {
        var value: Int32 = 1
        return setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    private func configureSocketTimeouts(_ sock: Int32, timeout: TimeInterval) {
        let wholeSeconds = Int(timeout)
        let microseconds = Int32((timeout - Double(wholeSeconds)) * 1_000_000)
        var value = timeval(tv_sec: wholeSeconds, tv_usec: microseconds)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    private func performHandshakeSync(clientID: String) throws {
        let handshake: [String: Any] = ["v": 1, "client_id": clientID]
        let payload = try JSONSerialization.data(withJSONObject: handshake)
        try self.sendFrameSync(opcode: .handshake, payload: payload)

        for _ in 0 ..< 4 {
            let (opcode, responseData) = try self.readFrameSync()
            switch opcode {
            case .ping:
                try self.sendFrameSync(opcode: .pong, payload: responseData)

            case .frame:
                if let json = try JSONSerialization.jsonObject(with: responseData) as? [String: Any],
                   let event = json["evt"] as? String,
                   event == "ERROR" {
                    let message = (json["data"] as? [String: Any])?["message"] as? String ?? "handshake rejected"
                    throw DiscordIPCError.handshakeFailed(message)
                }
                return

            case .close:
                throw DiscordIPCError.handshakeFailed("connection closed during handshake")

            case .handshake, .pong:
                continue
            }
        }
        throw DiscordIPCError.handshakeFailed("unexpected handshake response")
    }

    private func sendFrameSync(opcode: DiscordIPCOpcode, payload: Data) throws {
        guard self.fd >= 0 else { throw DiscordIPCError.disconnected }
        let frame = DiscordIPCFrame.encode(opcode: opcode, payload: payload)
        try frame.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                let result = Darwin.send(self.fd, base.advanced(by: sent), rawBuffer.count - sent, 0)
                if result > 0 {
                    sent += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    let err = errno
                    self.closeSync()
                    if result == 0 || err == EPIPE || err == ECONNRESET {
                        throw DiscordIPCError.disconnected
                    }
                    throw DiscordIPCError.ioFailed(err)
                }
            }
        }
    }

    private func readFrameSync() throws -> (opcode: DiscordIPCOpcode, payload: Data) {
        let headerData = try self.readExactSync(count: DiscordIPCFrame.headerBytes)
        guard let (opcode, length) = DiscordIPCFrame.decodeHeader(headerData) else {
            self.closeSync()
            throw DiscordIPCError.invalidFrame
        }
        let payload = length > 0 ? try self.readExactSync(count: length) : Data()
        return (opcode, payload)
    }

    private func readExactSync(count: Int) throws -> Data {
        guard self.fd >= 0 else { throw DiscordIPCError.disconnected }
        var data = Data(count: count)
        var received = 0
        try data.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while received < count {
                let result = Darwin.recv(self.fd, base.advanced(by: received), count - received, 0)
                if result > 0 {
                    received += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    let err = errno
                    self.closeSync()
                    if result == 0 || err == ECONNRESET {
                        throw DiscordIPCError.disconnected
                    }
                    throw DiscordIPCError.ioFailed(err)
                }
            }
        }
        return data
    }

    private func closeSync() {
        if self.fd >= 0 {
            Darwin.close(self.fd)
            self.fd = -1
        }
    }

    private static func makeUnixAddress(path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
            raw[bytes.count] = 0
        }
        return addr
    }
}
