import Darwin
import Foundation
@testable import UI

// MARK: - DiscordLocked

/// A lock-guarded box for test doubles that must be `Sendable`.
final class DiscordLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        self.stored = value
    }

    var value: Value {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.stored
    }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return body(&self.stored)
    }

    func update(_ body: (inout Value) -> Void) {
        self.lock.lock()
        defer { self.lock.unlock() }
        body(&self.stored)
    }
}

// MARK: - DiscordRecordingTransport

final class DiscordRecordingTransport: DiscordIPCTransport, @unchecked Sendable {
    struct State {
        var connectedClientIDs: [String] = []
        var frames: [(opcode: DiscordIPCOpcode, payload: Data)] = []
        var disconnectCount = 0
        var connectError: (any Error)?
        var sendError: (any Error)?
        var readError: (any Error)?
        var readPayload = Data(#"{"cmd":"SET_ACTIVITY","evt":null,"data":{}}"#.utf8)
    }

    private let state = DiscordLocked(State())

    var connectedClientIDs: [String] {
        self.state.value.connectedClientIDs
    }

    var frames: [(opcode: DiscordIPCOpcode, payload: Data)] {
        self.state.value.frames
    }

    var disconnectCount: Int {
        self.state.value.disconnectCount
    }

    func sentPayloads() -> [String] {
        self.state.value.frames.map { String(bytes: $0.payload, encoding: .utf8) ?? "" }
    }

    func setConnectError(_ error: (any Error)?) {
        self.state.update { $0.connectError = error }
    }

    func setSendError(_ error: (any Error)?) {
        self.state.update { $0.sendError = error }
    }

    func setReadError(_ error: (any Error)?) {
        self.state.update { $0.readError = error }
    }

    func connect(clientID: String) async throws {
        let error = self.state.withValue { state -> (any Error)? in
            state.connectedClientIDs.append(clientID)
            return state.connectError
        }
        if let error {
            throw error
        }
    }

    func sendFrame(opcode: DiscordIPCOpcode, payload: Data) async throws {
        let error = self.state.withValue { state -> (any Error)? in
            state.frames.append((opcode, payload))
            return state.sendError
        }
        if let error {
            throw error
        }
    }

    func readFrame() async throws -> (opcode: DiscordIPCOpcode, payload: Data) {
        let result = self.state.withValue { state -> ((opcode: DiscordIPCOpcode, payload: Data), (any Error)?) in
            ((.frame, state.readPayload), state.readError)
        }
        if let error = result.1 {
            throw error
        }
        return result.0
    }

    func disconnect() async {
        self.state.update { $0.disconnectCount += 1 }
    }
}

// MARK: - DiscordTestClock

final class DiscordTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    var now: Date {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.current
    }

    func advance(by seconds: TimeInterval) {
        self.lock.lock()
        self.current = self.current.addingTimeInterval(seconds)
        self.lock.unlock()
    }
}

// MARK: - DiscordControlledSleeper

/// Holds debounce sleeps until the test opens the gate, then resumes all
/// waiters. Cancellation still wakes a waiter with `CancellationError`.
final class DiscordControlledSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelled: Set<UUID> = []
    private var isOpen = false

    func sleep(_ duration: Duration) async throws {
        _ = duration
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                if self.isOpen {
                    self.lock.unlock()
                    continuation.resume()
                } else if self.cancelled.remove(id) != nil || Task.isCancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.waiters[id] = continuation
                    self.lock.unlock()
                }
            }
        } onCancel: {
            self.lock.lock()
            if let continuation = self.waiters.removeValue(forKey: id) {
                self.lock.unlock()
                continuation.resume(throwing: CancellationError())
            } else {
                self.cancelled.insert(id)
                self.lock.unlock()
            }
        }
    }

    func open() {
        self.lock.lock()
        self.isOpen = true
        let pending = self.waiters
        self.waiters.removeAll()
        self.lock.unlock()
        for (_, continuation) in pending {
            continuation.resume()
        }
    }
}

// MARK: - Waits

func discordWaitUntil(
    timeout: Duration = .seconds(10),
    _ condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() {
            return true
        }
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            return await condition()
        }
    }
    return await condition()
}

@MainActor
func discordWaitUntilMain(
    timeout: Duration = .seconds(20),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() {
            return true
        }
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            return condition()
        }
    }
    return condition()
}

// MARK: - Socket helpers

func makeDiscordTempDirectory() throws -> URL {
    let name = "bocan-discord-\(UUID().uuidString.prefix(8))"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

@discardableResult
func discordSetNoSigPipe(_ fd: Int32) -> Bool {
    var value: Int32 = 1
    return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size)) == 0
}

func discordSendAll(fd: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return true }
        var sent = 0
        while sent < raw.count {
            let result = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
            if result > 0 {
                sent += result
            } else if result < 0, errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

func discordReadExact(fd: Int32, count: Int) -> Data? {
    var buffer = Data(count: count)
    var received = 0
    let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        while received < count {
            let result = Darwin.recv(fd, base.advanced(by: received), count - received, 0)
            if result > 0 {
                received += result
            } else if result < 0, errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
    return ok ? buffer : nil
}

func discordBindListener(at path: String) throws -> Int32 {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw DiscordIPCError.ioFailed(errno) }
    // Set before bind/listen so every accepted connection inherits it; setting
    // it only after accept can fail with EINVAL if the peer has already closed.
    guard discordSetNoSigPipe(fd) else {
        let error = errno
        Darwin.close(fd)
        throw DiscordIPCError.ioFailed(error)
    }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
        Darwin.close(fd)
        throw DiscordIPCError.connectFailed(ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for (index, byte) in bytes.enumerated() {
            raw[index] = byte
        }
        raw[bytes.count] = 0
    }
    let bindResult = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPointer in
            Darwin.bind(fd, sockPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bindResult == 0 else {
        let error = errno
        Darwin.close(fd)
        throw DiscordIPCError.connectFailed(error)
    }
    guard Darwin.listen(fd, 1) == 0 else {
        let error = errno
        Darwin.close(fd)
        throw DiscordIPCError.connectFailed(error)
    }
    return fd
}
