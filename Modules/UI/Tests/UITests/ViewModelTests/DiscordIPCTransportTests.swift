import Darwin
import Foundation
import Testing
@testable import UI

// MARK: - DiscordIPCTransportTests

@Suite("Discord IPC transport")
struct DiscordIPCTransportTests {
    private static func acceptClient(_ serverFD: Int32) -> Int32 {
        Darwin.accept(serverFD, nil, nil)
    }

    private static func readHandshake(fd: Int32) -> Data? {
        guard let header = discordReadExact(fd: fd, count: DiscordIPCFrame.headerBytes),
              let frame = DiscordIPCFrame.decodeHeader(header),
              let payload = discordReadExact(fd: fd, count: frame.length) else {
            return nil
        }
        return payload
    }

    private static func sendReply(fd: Int32, json: String) {
        let frame = DiscordIPCFrame.encode(opcode: .frame, payload: Data(json.utf8))
        _ = discordSendAll(fd: fd, data: frame)
    }

    private func rejectingServer(serverFD: Int32) -> Task<Bool, Never> {
        Task.detached {
            let fd = Self.acceptClient(serverFD)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            guard discordSetNoSigPipe(fd) else { return false }
            guard Self.readHandshake(fd: fd) != nil else { return false }
            Self.sendReply(fd: fd, json: #"{"cmd":"DISPATCH","evt":"ERROR","data":{"message":"handshake rejected"}}"#)
            return true
        }
    }

    private func acceptingServer(serverFD: Int32) -> Task<Bool, Never> {
        Task.detached {
            let fd = Self.acceptClient(serverFD)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            guard discordSetNoSigPipe(fd) else { return false }
            guard Self.readHandshake(fd: fd) != nil else { return false }
            Self.sendReply(fd: fd, json: #"{"cmd":"DISPATCH","evt":"READY","data":{}}"#)
            return true
        }
    }

    @Test("socket ownership and trusted directory checks reject other users and shared paths")
    func ownershipChecks() throws {
        var info = stat()
        info.st_mode = mode_t(S_IFSOCK | 0o600)
        info.st_uid = getuid()
        #expect(UnixDiscordIPCTransport.isAcceptableSocket(info))

        info.st_uid = getuid() &+ 1
        #expect(!UnixDiscordIPCTransport.isAcceptableSocket(info))

        info.st_uid = getuid()
        info.st_mode = mode_t(S_IFREG | 0o600)
        #expect(!UnixDiscordIPCTransport.isAcceptableSocket(info))

        let directory = try makeDiscordTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(UnixDiscordIPCTransport.isTrustedDirectory(directory.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        #expect(!UnixDiscordIPCTransport.isTrustedDirectory(directory.path))
        let paths = UnixDiscordIPCTransport.candidateSocketPaths(environment: ["TMPDIR": directory.path])
        #expect(!paths.contains { $0.hasPrefix(directory.path) })
    }

    @Test("handshake rejection tries the next socket candidate")
    func handshakeFailureFallsThrough() async throws {
        let directory = try makeDiscordTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstPath = directory.appendingPathComponent("a.sock").path
        let secondPath = directory.appendingPathComponent("b.sock").path
        let firstFD = try discordBindListener(at: firstPath)
        defer { Darwin.close(firstFD) }
        let secondFD = try discordBindListener(at: secondPath)
        defer { Darwin.close(secondFD) }

        let first = self.rejectingServer(serverFD: firstFD)
        let second = self.acceptingServer(serverFD: secondFD)
        let transport = UnixDiscordIPCTransport(
            socketPathsProvider: { [firstPath, secondPath] },
            responseTimeout: 1
        )
        try await transport.connect(clientID: "123456789012345678")
        await transport.disconnect()

        #expect(await first.value)
        #expect(await second.value)
    }

    @Test("handshake error is reported when no other candidate is available")
    func handshakeErrorPropagates() async throws {
        let directory = try makeDiscordTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("a.sock").path
        let serverFD = try discordBindListener(at: path)
        defer { Darwin.close(serverFD) }
        let server = self.rejectingServer(serverFD: serverFD)
        let transport = UnixDiscordIPCTransport(
            socketPathsProvider: { [path] },
            responseTimeout: 1
        )
        do {
            try await transport.connect(clientID: "123456789012345678")
            Issue.record("Expected handshakeFailed")
        } catch let error as DiscordIPCError {
            #expect(error == .handshakeFailed("handshake rejected"))
        }
        #expect(await server.value)
    }

    @Test("a read timeout closes the socket so later sends fail as disconnected")
    func readTimeoutClosesSocket() async throws {
        let directory = try makeDiscordTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("a.sock").path
        let serverFD = try discordBindListener(at: path)
        defer { Darwin.close(serverFD) }
        let releaseServer = DiscordLocked(false)
        defer { releaseServer.update { $0 = true } }
        let server = Task.detached { () -> Bool in
            let fd = Self.acceptClient(serverFD)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            guard discordSetNoSigPipe(fd) else { return false }
            guard Self.readHandshake(fd: fd) != nil else { return false }
            Self.sendReply(fd: fd, json: #"{"cmd":"DISPATCH","evt":"READY","data":{}}"#)
            while !releaseServer.value {
                do {
                    try await Task.sleep(for: .milliseconds(5))
                } catch {
                    break
                }
            }
            return true
        }
        let transport = UnixDiscordIPCTransport(
            socketPathsProvider: { [path] },
            handshakeTimeout: 5,
            responseTimeout: 0.05
        )
        try await transport.connect(clientID: "123456789012345678")
        try await transport.sendFrame(opcode: .frame, payload: Data("{}".utf8))
        do {
            _ = try await transport.readFrame()
            Issue.record("Expected read failure")
        } catch let error as DiscordIPCError {
            if case .ioFailed = error {
                // Expected timeout error.
            } else {
                Issue.record("Expected ioFailed for timeout, got \(error)")
            }
        }
        do {
            try await transport.sendFrame(opcode: .frame, payload: Data("{}".utf8))
            Issue.record("Expected disconnected after timeout closed the socket")
        } catch let error as DiscordIPCError {
            #expect(error == .disconnected)
        }
        releaseServer.update { $0 = true }
        await transport.disconnect()
        #expect(await server.value)
    }
}
