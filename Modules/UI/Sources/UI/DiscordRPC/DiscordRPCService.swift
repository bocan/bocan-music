import Foundation
import Observability

// MARK: - DiscordRPCService

/// Manages the Discord IPC lifecycle, leading-edge immediate updates, burst
/// debouncing, backoff, and non-blocking album art URL resolution.
public actor DiscordRPCService {
    private let transport: any DiscordIPCTransport
    private let artworkResolver: DiscordArtworkResolver
    private let pid: Int32
    private let burstWindow: TimeInterval
    private let debounceDuration: Duration
    private let now: @Sendable () -> Date
    private let debounceSleep: @Sendable (Duration) async throws -> Void
    private let log = AppLogger.make(.ui)

    private var enabled = false
    private var clientID: String?
    private var showWhenPaused = false
    private var showPodcastsAndRadio = true
    private var fetchArtwork = false
    private var displayMode: DiscordStatusDisplayMode = .song

    private var status: DiscordRPCStatus = .disabled
    private var isConnected = false
    private var lastSnapshot: DiscordPresenceSnapshot?
    private var lastPushedSnapshot: DiscordPresenceSnapshot?
    private var lastPushedAt: Date?
    private var lastConnectAttemptAt: Date?
    private var reconnectBackoffSeconds: TimeInterval = 5
    private var pendingDebounceTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    /// Creates a service managing Discord IPC state and artwork lookups.
    public init(
        transport: any DiscordIPCTransport = UnixDiscordIPCTransport(),
        artworkResolver: DiscordArtworkResolver = DiscordArtworkResolver(),
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        burstWindow: TimeInterval = 1.0,
        debounceDuration: Duration = .milliseconds(350),
        now: @escaping @Sendable () -> Date = { Date() },
        debounceSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.artworkResolver = artworkResolver
        self.pid = pid
        self.burstWindow = burstWindow
        self.debounceDuration = debounceDuration
        self.now = now
        self.debounceSleep = debounceSleep
    }

    /// Returns the service's current connection and configuration status.
    public func currentStatus() -> DiscordRPCStatus {
        self.status
    }

    /// Applies updated settings. Disabling or removing the Application ID clears
    /// presence immediately and closes any open IPC socket.
    public func configure(
        enabled: Bool,
        clientID: String?,
        showWhenPaused: Bool,
        showPodcastsAndRadio: Bool,
        fetchArtwork: Bool = false,
        displayMode: DiscordStatusDisplayMode = .song
    ) async {
        let normalizedID = DiscordRPCConfig.sanitizedClientID(clientID)
        let clientChanged = self.clientID != normalizedID
        let configChanged = self.enabled != enabled
            || clientChanged
            || self.showWhenPaused != showWhenPaused
            || self.showPodcastsAndRadio != showPodcastsAndRadio
            || self.fetchArtwork != fetchArtwork
            || self.displayMode != displayMode

        self.enabled = enabled
        self.clientID = normalizedID
        self.showWhenPaused = showWhenPaused
        self.showPodcastsAndRadio = showPodcastsAndRadio
        self.fetchArtwork = fetchArtwork
        self.displayMode = displayMode

        guard configChanged else { return }
        self.pendingDebounceTask?.cancel()
        self.pendingDebounceTask = nil
        self.artworkTask?.cancel()
        self.artworkTask = nil

        if !enabled {
            await self.clearAndDisconnect(newStatus: .disabled)
            return
        }
        guard normalizedID != nil else {
            await self.clearAndDisconnect(newStatus: .missingClientID)
            return
        }
        if clientChanged, self.isConnected {
            await self.clearAndDisconnect(newStatus: .waitingForDiscord)
        }
        self.lastConnectAttemptAt = nil
        self.reconnectBackoffSeconds = 5
        self.lastPushedSnapshot = nil
        if self.lastSnapshot != nil || self.isConnected {
            await self.flushNow()
        }
    }

    /// Feeds a new playback snapshot. Steady progression is ignored, isolated
    /// changes push immediately (leading edge), and rapid bursts within
    /// ``burstWindow`` coalesce with a short trailing debounce.
    public func update(snapshot: DiscordPresenceSnapshot?) async {
        self.lastSnapshot = snapshot
        guard self.enabled else { return }
        guard self.clientID != nil else {
            self.status = .missingClientID
            return
        }

        let currentTime = self.now()
        if let snapshot {
            let elapsed = self.lastPushedAt.map { currentTime.timeIntervalSince($0) } ?? 0
            if self.isConnected, !snapshot.significantlyDiffers(from: self.lastPushedSnapshot, elapsed: elapsed) {
                return
            }
        } else if self.lastPushedSnapshot == nil, self.isConnected {
            return
        }

        if !self.isConnected, !self.shouldAttemptReconnect(at: currentTime) {
            return
        }

        let isLeadingEdge = self.debounceDuration <= .zero
            || self.lastPushedAt == nil
            || currentTime.timeIntervalSince(self.lastPushedAt ?? .distantPast) >= self.burstWindow

        self.pendingDebounceTask?.cancel()
        self.pendingDebounceTask = nil

        if isLeadingEdge {
            await self.flushNow()
            return
        }

        let delay = self.debounceDuration
        let sleep = self.debounceSleep
        self.pendingDebounceTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.flushNow()
        }
    }

    /// Immediately sends the latest snapshot (connecting if needed). Artwork
    /// lookup runs in the background on cache misses so it never delays the
    /// initial `SET_ACTIVITY` update.
    public func flushNow() async {
        self.pendingDebounceTask?.cancel()
        self.pendingDebounceTask = nil

        guard self.enabled else {
            await self.clearAndDisconnect(newStatus: .disabled)
            return
        }
        guard let clientID = self.clientID else {
            await self.clearAndDisconnect(newStatus: .missingClientID)
            return
        }

        let timestamp = self.now()
        if !self.isConnected {
            let connected = await self.connectIfNeeded(at: timestamp, clientID: clientID)
            guard connected else { return }
        }

        let (resolvedArtworkURL, shouldFetchInBackground) = await self.lookupCachedArtwork()
        let sent = await self.sendSnapshot(self.lastSnapshot, artworkURL: resolvedArtworkURL, at: timestamp)
        guard sent else { return }

        self.artworkTask?.cancel()
        self.artworkTask = nil
        if let target = shouldFetchInBackground {
            let resolver = self.artworkResolver
            self.artworkTask = Task { [weak self] in
                let url = await resolver.resolveArtworkURL(
                    artist: target.artist,
                    album: target.album,
                    title: target.title,
                    releaseID: target.musicbrainzReleaseID,
                    releaseGroupID: target.musicbrainzReleaseGroupID
                )
                guard !Task.isCancelled, let url else { return }
                await self?.applyResolvedArtwork(url, for: target)
            }
        }
    }

    private func connectIfNeeded(at timestamp: Date, clientID: String) async -> Bool {
        guard self.shouldAttemptReconnect(at: timestamp) else { return false }
        self.lastConnectAttemptAt = timestamp
        do {
            try await self.transport.connect(clientID: clientID)
            self.isConnected = true
            self.status = .connected
            self.reconnectBackoffSeconds = 5
            self.log.info("discord.rpc.connected")
            return true
        } catch let error as DiscordIPCError {
            self.handleIPCConnectError(error)
            return false
        } catch {
            self.status = .waitingForDiscord
            self.bumpBackoff()
            self.log.debug("discord.rpc.connect_failed", ["error": String(reflecting: error)])
            return false
        }
    }

    private func handleIPCConnectError(_ error: DiscordIPCError) {
        switch error {
        case .permissionDenied:
            self.status = .sandboxBlocked
            self.reconnectBackoffSeconds = 30
            self.log.warning("discord.rpc.sandbox_blocked")

        case .socketNotFound:
            self.status = .waitingForDiscord
            self.bumpBackoff()

        default:
            self.status = .waitingForDiscord
            self.bumpBackoff()
            self.log.debug("discord.rpc.connect_failed", ["error": String(describing: error)])
        }
    }

    private func lookupCachedArtwork() async -> (URL?, DiscordPresenceSnapshot?) {
        guard self.fetchArtwork, let snapshot = self.lastSnapshot, !snapshot.isLiveRadio else {
            return (nil, nil)
        }
        let cached = await self.artworkResolver.cachedArtworkURL(
            artist: snapshot.artist,
            album: snapshot.album,
            title: snapshot.title,
            releaseID: snapshot.musicbrainzReleaseID,
            releaseGroupID: snapshot.musicbrainzReleaseGroupID
        )
        switch cached {
        case let .hit(url):
            return (url, nil)

        case .miss:
            return (nil, nil)

        case .uncached:
            return (nil, snapshot)
        }
    }

    /// Clears Rich Presence (if connected) and shuts down the IPC socket cleanly.
    public func stop() async {
        self.pendingDebounceTask?.cancel()
        self.pendingDebounceTask = nil
        self.artworkTask?.cancel()
        self.artworkTask = nil
        self.enabled = false
        await self.clearAndDisconnect(newStatus: .disabled)
    }

    // MARK: - Helpers

    private func sendSnapshot(
        _ snapshot: DiscordPresenceSnapshot?,
        artworkURL: URL?,
        at timestamp: Date
    ) async -> Bool {
        let activity = snapshot.flatMap {
            DiscordActivityPayload.make(
                from: $0,
                showWhenPaused: self.showWhenPaused,
                showPodcastsAndRadio: self.showPodcastsAndRadio,
                now: timestamp,
                artworkURL: artworkURL,
                displayMode: self.displayMode
            )
        }

        do {
            let payload = try DiscordActivityPayload.encodeSetActivityCommand(pid: self.pid, activity: activity)
            try await self.transport.sendFrame(opcode: .frame, payload: payload)
            await self.drainSingleReply()
            self.lastPushedSnapshot = snapshot
            self.lastPushedAt = timestamp
            return true
        } catch {
            self.log.debug("discord.rpc.send_failed", ["error": String(reflecting: error)])
            await self.transport.disconnect()
            self.isConnected = false
            self.status = .waitingForDiscord
            self.bumpBackoff()
            return false
        }
    }

    private func applyResolvedArtwork(_ url: URL, for target: DiscordPresenceSnapshot) async {
        guard self.enabled,
              self.fetchArtwork,
              self.isConnected,
              let current = self.lastSnapshot,
              current.title == target.title,
              current.artist == target.artist,
              current.album == target.album else {
            return
        }
        _ = await self.sendSnapshot(current, artworkURL: url, at: self.now())
    }

    private func shouldAttemptReconnect(at time: Date) -> Bool {
        guard let last = self.lastConnectAttemptAt else { return true }
        return time.timeIntervalSince(last) >= self.reconnectBackoffSeconds
    }

    private func bumpBackoff() {
        self.reconnectBackoffSeconds = min(30, self.reconnectBackoffSeconds * 2)
    }

    private func clearAndDisconnect(newStatus: DiscordRPCStatus) async {
        self.artworkTask?.cancel()
        self.artworkTask = nil
        if self.isConnected {
            do {
                let clear = try DiscordActivityPayload.encodeSetActivityCommand(pid: self.pid, activity: nil)
                try await self.transport.sendFrame(opcode: .frame, payload: clear)
            } catch {
                self.log.debug("discord.rpc.clear_failed", ["error": String(reflecting: error)])
            }
            await self.transport.disconnect()
            self.isConnected = false
        }
        self.lastPushedSnapshot = nil
        self.lastPushedAt = nil
        self.status = newStatus
    }

    private func drainSingleReply() async {
        do {
            let (opcode, payload) = try await self.transport.readFrame()
            switch opcode {
            case .ping:
                try await self.transport.sendFrame(opcode: .pong, payload: payload)

            case .close:
                await self.transport.disconnect()
                self.isConnected = false
                self.status = .waitingForDiscord

            case .frame, .handshake, .pong:
                break
            }
        } catch {
            await self.transport.disconnect()
            self.isConnected = false
            self.status = .waitingForDiscord
            self.bumpBackoff()
        }
    }
}
