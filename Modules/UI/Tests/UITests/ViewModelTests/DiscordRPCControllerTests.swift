import Foundation
import Playback
import Testing
@testable import Persistence
@testable import UI

// MARK: - DiscordRPCControllerTests

@Suite("Discord RPC controller")
@MainActor
struct DiscordRPCControllerTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "discord-rpc-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    private func makeService(transport: DiscordRecordingTransport, clock: DiscordTestClock) -> DiscordRPCService {
        DiscordRPCService(transport: transport, pid: 42, debounceDuration: .zero) { clock.now }
    }

    private func makeTrack(_ title: String, now: Int64) -> Track {
        Track(
            fileURL: "file:///tmp/\(title).flac",
            fileSize: 1024,
            fileMtime: now,
            fileFormat: "flac",
            duration: 240,
            title: title,
            addedAt: now,
            updatedAt: now
        )
    }

    private func makePlayingViewModel(
        title: String,
        engine: MockTransport
    ) async throws -> NowPlayingViewModel {
        let database = try await Database(location: .inMemory)
        let vm = NowPlayingViewModel(engine: engine, database: database)
        engine.emit(.playing)
        let playing = await discordWaitUntilMain {
            vm.isPlaying
        }
        #expect(playing)
        let now = Int64(Date().timeIntervalSince1970)
        vm.setCurrentTrack(self.makeTrack(title, now: now))
        #expect(vm.title == title)
        return vm
    }

    @Test("start pushes playback state and observes track changes until stop")
    func observesPlaybackAndStops() async throws {
        let (defaults, suiteName) = try self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: DiscordRPCConfig.enabledKey)
        defaults.set("123456789012345678", forKey: DiscordRPCConfig.customClientIDKey)
        defaults.set(false, forKey: DiscordRPCConfig.fetchArtworkKey)

        let transport = DiscordRecordingTransport()
        let service = self.makeService(transport: transport, clock: DiscordTestClock())
        let vm = try await self.makePlayingViewModel(title: "Track A", engine: MockTransport())
        let controller = DiscordRPCController(service: service, defaults: defaults)

        controller.start(observing: vm)
        let firstSent = await discordWaitUntilMain {
            transport.sentPayloads().contains { $0.contains("Track A") }
        }
        #expect(firstSent)

        let now = Int64(Date().timeIntervalSince1970)
        vm.setCurrentTrack(self.makeTrack("Track B", now: now))
        let secondSent = await discordWaitUntilMain {
            transport.sentPayloads().contains { $0.contains("Track B") }
        }
        #expect(secondSent)

        await controller.stop()
        #expect(await service.currentStatus() == .disabled)
        #expect(transport.disconnectCount >= 1)
        #expect(transport.sentPayloads().last?.contains("\"activity\":null") == true)

        let frameCount = transport.frames.count
        vm.setCurrentTrack(self.makeTrack("Track C", now: now))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.frames.count == frameCount)
    }

    @Test("start stays idle until the Discord preference is enabled")
    func preferenceChangeStartsSharing() async throws {
        let (defaults, suiteName) = try self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: DiscordRPCConfig.enabledKey)
        defaults.set("123456789012345678", forKey: DiscordRPCConfig.customClientIDKey)

        let transport = DiscordRecordingTransport()
        let service = self.makeService(transport: transport, clock: DiscordTestClock())
        let vm = try await self.makePlayingViewModel(title: "Track A", engine: MockTransport())
        let controller = DiscordRPCController(service: service, defaults: defaults)

        controller.start(observing: vm)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.connectedClientIDs.isEmpty)
        #expect(transport.frames.isEmpty)

        defaults.set(true, forKey: DiscordRPCConfig.enabledKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        let sent = await discordWaitUntilMain {
            transport.sentPayloads().contains { $0.contains("Track A") }
        }
        #expect(sent)
        await controller.stop()
    }
}
