import Foundation
import Observation

// MARK: - DiscordRPCController

/// Main-actor bridge that reacts immediately to `NowPlayingViewModel` changes
/// (via `withObservationTracking`) and `UserDefaults` preference edits,
/// forwarding updates off the main actor to ``DiscordRPCService``.
@MainActor
public final class DiscordRPCController {
    /// The underlying Discord Rich Presence service actor.
    public let service: DiscordRPCService

    private weak var vm: NowPlayingViewModel?
    private let defaults: UserDefaults
    private var workerTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var triggerContinuation: AsyncStream<Void>.Continuation?
    private nonisolated(unsafe) var defaultsObserver: NSObjectProtocol?
    private var isTracking = false

    /// Creates a controller forwarding state updates to `service`.
    public init(
        service: DiscordRPCService = DiscordRPCService(),
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.defaults = defaults
    }

    deinit {
        if let observer = self.defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Starts observing playback state and Discord preferences immediately.
    public func start(observing vm: NowPlayingViewModel) {
        self.cancelTasks()
        self.vm = vm
        self.isTracking = true

        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.triggerContinuation = continuation

        self.defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.signalUpdate()
            }
        }

        self.workerTask = Task { [weak self] in
            await self?.pushCurrentState()
            for await _ in stream {
                guard !Task.isCancelled, let self else { break }
                await self.pushCurrentState()
            }
        }

        // Low-frequency fallback tick so reconnect backoff retries even when
        // playback sits on a single long track while Discord launches.
        self.retryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.signalUpdate()
            }
        }

        self.armObservation()
    }

    /// Stops observation, clears Discord Rich Presence, and closes the socket.
    public func stop() async {
        self.cancelTasks()
        await self.service.stop()
    }

    // MARK: - Helpers

    private func cancelTasks() {
        self.isTracking = false
        self.workerTask?.cancel()
        self.workerTask = nil
        self.retryTask?.cancel()
        self.retryTask = nil
        self.triggerContinuation?.finish()
        self.triggerContinuation = nil
        if let observer = self.defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
            self.defaultsObserver = nil
        }
    }

    private func signalUpdate() {
        self.triggerContinuation?.yield(())
    }

    private func armObservation() {
        guard self.isTracking, let vm = self.vm else { return }
        withObservationTracking {
            _ = vm.title
            _ = vm.artist
            _ = vm.album
            _ = vm.duration
            _ = vm.position
            _ = vm.playbackRate
            _ = vm.isPlaying
            _ = vm.isPaused
            _ = vm.isPodcast
            _ = vm.nowPlayingRadioStreamURL
            _ = vm.nowPlayingRadioStationName
            _ = vm.currentTrack
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isTracking else { return }
                self.signalUpdate()
                self.armObservation()
            }
        }
    }

    private func pushCurrentState() async {
        let defaults = self.defaults
        let enabled = defaults.bool(forKey: DiscordRPCConfig.enabledKey)
        let showWhenPaused = defaults.bool(forKey: DiscordRPCConfig.showWhenPausedKey)
        let showPodcastsAndRadio = defaults.object(forKey: DiscordRPCConfig.showPodcastsAndRadioKey) as? Bool ?? true
        let fetchArtwork = defaults.object(forKey: DiscordRPCConfig.fetchArtworkKey) as? Bool ?? false
        let displayMode = defaults.string(forKey: DiscordRPCConfig.statusDisplayKey)
            .flatMap(DiscordStatusDisplayMode.init(rawValue:)) ?? .song
        let customClientID = defaults.string(forKey: DiscordRPCConfig.customClientIDKey)
        let resolvedID = DiscordRPCConfig.resolveClientID(customOverride: customClientID)

        await self.service.configure(
            enabled: enabled,
            clientID: resolvedID,
            showWhenPaused: showWhenPaused,
            showPodcastsAndRadio: showPodcastsAndRadio,
            fetchArtwork: fetchArtwork,
            displayMode: displayMode
        )

        if enabled, let vm = self.vm {
            let snapshot = Self.makeSnapshot(from: vm)
            await self.service.update(snapshot: snapshot)
        }
    }

    private static func makeSnapshot(from vm: NowPlayingViewModel) -> DiscordPresenceSnapshot? {
        let isLiveRadio = vm.nowPlayingRadioStreamURL != nil
        guard vm.isPlaying || vm.isPaused, !vm.title.isEmpty else {
            return nil
        }
        return DiscordPresenceSnapshot(
            title: vm.title,
            artist: vm.artist,
            album: vm.album,
            duration: vm.duration,
            position: vm.position,
            playbackRate: vm.playbackRate,
            isPlaying: vm.isPlaying,
            isPaused: vm.isPaused,
            isPodcast: vm.isPodcast,
            isLiveRadio: isLiveRadio,
            radioStationName: vm.nowPlayingRadioStationName,
            musicbrainzReleaseID: vm.currentTrack?.musicbrainzReleaseID,
            musicbrainzReleaseGroupID: vm.currentTrack?.musicbrainzReleaseGroupID
        )
    }
}
