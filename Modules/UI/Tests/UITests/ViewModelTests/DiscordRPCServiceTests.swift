import Foundation
import Testing
@testable import UI

// MARK: - DiscordRPCServiceTests

@Suite("Discord RPC service")
struct DiscordRPCServiceTests {
    private func snapshot(_ title: String, position: TimeInterval = 10) -> DiscordPresenceSnapshot {
        DiscordPresenceSnapshot(
            title: title,
            artist: "Artist",
            album: "Album",
            duration: 240,
            position: position,
            playbackRate: 1.0,
            isPlaying: true,
            isPaused: false
        )
    }

    private func makeService(
        transport: DiscordRecordingTransport,
        clock: DiscordTestClock,
        debounceDuration: Duration = .zero,
        sleeper: DiscordControlledSleeper? = nil
    ) -> DiscordRPCService {
        let sleep: @Sendable (Duration) async throws -> Void = if let sleeper {
            { try await sleeper.sleep($0) }
        } else {
            { try await Task.sleep(for: $0) }
        }
        return DiscordRPCService(
            transport: transport,
            pid: 42,
            burstWindow: 1.0,
            debounceDuration: debounceDuration,
            now: { clock.now },
            debounceSleep: sleep
        )
    }

    @Test("leading edge flushes and burst updates coalesce to the latest snapshot")
    func debounceCoalescesBursts() async {
        let transport = DiscordRecordingTransport()
        let clock = DiscordTestClock()
        let sleeper = DiscordControlledSleeper()
        let service = self.makeService(
            transport: transport,
            clock: clock,
            debounceDuration: .milliseconds(50),
            sleeper: sleeper
        )
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )

        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.frames.count == 1)
        #expect(transport.sentPayloads()[0].contains("Track A"))

        await service.update(snapshot: self.snapshot("Track B"))
        await service.update(snapshot: self.snapshot("Track C"))
        #expect(transport.frames.count == 1, "nothing flushes while the debounce sleep is held")
        sleeper.open()
        let delivered = await discordWaitUntil {
            transport.frames.count == 2
                && transport.sentPayloads().last?.contains("Track C") == true
        }
        #expect(delivered)
        #expect(transport.sentPayloads().contains { $0.contains("Track B") } == false)

        clock.advance(by: 11)
        await service.update(snapshot: self.snapshot("Track D")) // leading edge after burst window
        #expect(transport.frames.count == 3)
        #expect(transport.sentPayloads().last?.contains("Track D") == true)
    }

    @Test("connection failures back off exponentially until a retry succeeds")
    func reconnectBackoff() async {
        let transport = DiscordRecordingTransport()
        transport.setConnectError(DiscordIPCError.socketNotFound)
        let clock = DiscordTestClock()
        let service = self.makeService(transport: transport, clock: clock)
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )

        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 1)
        #expect(await service.currentStatus() == .waitingForDiscord)

        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 1)

        clock.advance(by: 9.9)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 1)

        clock.advance(by: 0.2)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 2) // second attempt, then backoff becomes 20s

        clock.advance(by: 19)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 2)

        transport.setConnectError(nil)
        clock.advance(by: 2)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 3)
        #expect(await service.currentStatus() == .connected)
        #expect(transport.frames.count == 1)
        #expect(transport.sentPayloads()[0].contains("Track A"))
    }

    @Test("permission denial reports sandboxBlocked and waits 30 seconds before retrying")
    func permissionDeniedStatus() async {
        let transport = DiscordRecordingTransport()
        transport.setConnectError(DiscordIPCError.permissionDenied(EACCES))
        let clock = DiscordTestClock()
        let service = self.makeService(transport: transport, clock: clock)
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )

        await service.update(snapshot: self.snapshot("Track A"))
        #expect(await service.currentStatus() == .sandboxBlocked)
        #expect(transport.connectedClientIDs.count == 1)

        clock.advance(by: 29)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 1)

        clock.advance(by: 2)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.connectedClientIDs.count == 2)
    }

    @Test("stop clears activity, disconnects, cancels a pending debounce, and ignores later updates")
    func stopClearsAndDisconnects() async throws {
        let transport = DiscordRecordingTransport()
        let clock = DiscordTestClock()
        let service = self.makeService(transport: transport, clock: clock, debounceDuration: .milliseconds(50))
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )

        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.frames.count == 1)
        await service.update(snapshot: self.snapshot("Track B"))
        await service.stop()

        #expect(await service.currentStatus() == .disabled)
        #expect(transport.disconnectCount == 1)
        #expect(transport.sentPayloads().last?.contains("\"activity\":null") == true)

        try await Task.sleep(for: .milliseconds(120))
        let frameCount = transport.frames.count
        await service.update(snapshot: self.snapshot("Track C"))
        #expect(transport.frames.count == frameCount)
        #expect(transport.disconnectCount == 1)
    }

    @Test("send and read failures disconnect and enter backoff")
    func transportFailuresDisconnect() async {
        let transport = DiscordRecordingTransport()
        let clock = DiscordTestClock()
        let service = self.makeService(transport: transport, clock: clock)
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )

        transport.setSendError(DiscordIPCError.disconnected)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(await service.currentStatus() == .waitingForDiscord)
        #expect(transport.disconnectCount == 1)

        transport.setSendError(nil)
        transport.setReadError(DiscordIPCError.ioFailed(EIO))
        clock.advance(by: 11)
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(await service.currentStatus() == .waitingForDiscord)
        #expect(transport.disconnectCount == 2)
    }

    @Test("disabling or removing the client ID clears presence and reports the new state")
    func disablingClearsPresence() async {
        let transport = DiscordRecordingTransport()
        let clock = DiscordTestClock()
        let service = self.makeService(transport: transport, clock: clock)
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )
        await service.update(snapshot: self.snapshot("Track A"))
        #expect(transport.frames.count == 1)

        await service.configure(
            enabled: false,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )
        #expect(await service.currentStatus() == .disabled)
        #expect(transport.sentPayloads().last?.contains("\"activity\":null") == true)
        #expect(transport.disconnectCount == 1)

        await service.configure(
            enabled: true,
            clientID: "not-a-number",
            showWhenPaused: false,
            showPodcastsAndRadio: true,
            fetchArtwork: false
        )
        #expect(await service.currentStatus() == .missingClientID)
    }
}
