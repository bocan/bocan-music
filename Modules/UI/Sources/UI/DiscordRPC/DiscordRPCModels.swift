import Foundation

// MARK: - DiscordIPCOpcode

/// Wire opcodes for Discord's local IPC binary framing protocol.
public enum DiscordIPCOpcode: UInt32, Sendable, Equatable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

// MARK: - DiscordIPCFrame

/// Encodes and validates Discord IPC 8-byte little-endian frame headers.
public enum DiscordIPCFrame: Sendable {
    public static let headerBytes = 8
    public static let maxPayloadBytes = 1_048_576

    /// Encodes a single Discord IPC frame (`opcode: UInt32 LE`, `length: UInt32 LE`, payload).
    public static func encode(opcode: DiscordIPCOpcode, payload: Data) -> Data {
        var data = Data(capacity: Self.headerBytes + payload.count)
        var rawOpcode = opcode.rawValue.littleEndian
        var rawLength = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &rawOpcode) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &rawLength) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    /// Decodes an 8-byte Discord IPC frame header, rejecting unknown opcodes or
    /// payloads larger than ``maxPayloadBytes``.
    public static func decodeHeader(_ data: Data) -> (opcode: DiscordIPCOpcode, length: Int)? {
        guard data.count >= self.headerBytes else { return nil }
        let start = data.startIndex
        let rawOpcode: UInt32 = (0 ..< 4).reduce(0) { acc, i in
            acc | (UInt32(data[start + i]) << (UInt32(i) * 8))
        }
        let rawLength: UInt32 = (0 ..< 4).reduce(0) { acc, i in
            acc | (UInt32(data[start + 4 + i]) << (UInt32(i) * 8))
        }
        guard let opcode = DiscordIPCOpcode(rawValue: rawOpcode) else { return nil }
        let length = Int(rawLength)
        guard length >= 0, length <= Self.maxPayloadBytes else { return nil }
        return (opcode, length)
    }
}

// MARK: - DiscordRPCStatus

/// High-level connection state for Discord Rich Presence.
public enum DiscordRPCStatus: String, Sendable, Equatable {
    case disabled
    case missingClientID
    case waitingForDiscord
    case connected
    case sandboxBlocked
}

// MARK: - DiscordPresenceSnapshot

/// Immutable playback snapshot fed into ``DiscordRPCService``.
public struct DiscordPresenceSnapshot: Sendable, Equatable {
    public let title: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval
    public let position: TimeInterval
    public let playbackRate: Float
    public let isPlaying: Bool
    public let isPaused: Bool
    public let isPodcast: Bool
    public let isLiveRadio: Bool
    public let radioStationName: String?
    public let musicbrainzReleaseID: String?
    public let musicbrainzReleaseGroupID: String?

    public init(
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval,
        position: TimeInterval,
        playbackRate: Float,
        isPlaying: Bool,
        isPaused: Bool,
        isPodcast: Bool = false,
        isLiveRadio: Bool = false,
        radioStationName: String? = nil,
        musicbrainzReleaseID: String? = nil,
        musicbrainzReleaseGroupID: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.playbackRate = playbackRate
        self.isPlaying = isPlaying
        self.isPaused = isPaused
        self.isPodcast = isPodcast
        self.isLiveRadio = isLiveRadio
        self.radioStationName = radioStationName
        self.musicbrainzReleaseID = musicbrainzReleaseID
        self.musicbrainzReleaseGroupID = musicbrainzReleaseGroupID
    }

    /// Returns `true` when metadata, playback state, rate, or seek position
    /// changed enough to warrant sending a new `SET_ACTIVITY` update to Discord.
    public func significantlyDiffers(
        from previous: Self?,
        elapsed: TimeInterval,
        driftTolerance: TimeInterval = 2.5
    ) -> Bool {
        guard let previous else { return true }
        if self.title != previous.title
            || self.artist != previous.artist
            || self.album != previous.album
            || self.duration != previous.duration
            || self.playbackRate != previous.playbackRate
            || self.isPlaying != previous.isPlaying
            || self.isPaused != previous.isPaused
            || self.isPodcast != previous.isPodcast
            || self.isLiveRadio != previous.isLiveRadio
            || self.radioStationName != previous.radioStationName
            || self.musicbrainzReleaseID != previous.musicbrainzReleaseID
            || self.musicbrainzReleaseGroupID != previous.musicbrainzReleaseGroupID {
            return true
        }
        guard self.isPlaying, !self.isLiveRadio else {
            return false
        }
        let expected = previous.position + max(0, elapsed) * Double(previous.playbackRate)
        return abs(self.position - expected) > driftTolerance
    }
}

// MARK: - DiscordActivityPayload

/// Timestamps sent inside a Discord Rich Presence `SET_ACTIVITY` payload.
public struct DiscordActivityTimestamps: Sendable, Equatable, Encodable {
    public let start: Int64
    public let end: Int64?

    public init(start: Int64, end: Int64? = nil) {
        self.start = start
        self.end = end
    }
}

/// Asset keys and hover text sent inside a Discord Rich Presence payload.
public struct DiscordActivityAssets: Sendable, Equatable, Encodable {
    public let largeImage: String
    public let largeText: String?
    public let smallImage: String?
    public let smallText: String?

    enum CodingKeys: String, CodingKey {
        case largeImage = "large_image"
        case largeText = "large_text"
        case smallImage = "small_image"
        case smallText = "small_text"
    }

    public init(
        largeImage: String,
        largeText: String? = nil,
        smallImage: String? = nil,
        smallText: String? = nil
    ) {
        self.largeImage = largeImage
        self.largeText = largeText
        self.smallImage = smallImage
        self.smallText = smallText
    }
}

/// Discord Rich Presence `SET_ACTIVITY` payload (`type = 2`, Listening).
public struct DiscordActivityPayload: Sendable, Equatable, Encodable {
    public typealias Timestamps = DiscordActivityTimestamps
    public typealias Assets = DiscordActivityAssets

    public let type: Int
    /// Discord status display mode: `2` displays `details` (the track title)
    /// as "Listening to <song title>" instead of the app name.
    public let statusDisplayType: Int
    public let details: String
    public let state: String?
    public let timestamps: Timestamps?
    public let assets: Assets

    enum CodingKeys: String, CodingKey {
        case type
        case statusDisplayType = "status_display_type"
        case details
        case state
        case timestamps
        case assets
    }

    public init(
        details: String,
        state: String?,
        timestamps: Timestamps?,
        assets: Assets,
        type: Int = 2,
        statusDisplayType: Int = 2
    ) {
        self.type = type
        self.statusDisplayType = statusDisplayType
        self.details = details
        self.state = state
        self.timestamps = timestamps
        self.assets = assets
    }

    /// Trims whitespace, pads 1-character strings to satisfy Discord's 2-character
    /// minimum, and truncates safely to 128 characters.
    public static func clampField(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count == 1 {
            return trimmed + " "
        }
        if trimmed.count > 128 {
            return String(trimmed.prefix(128))
        }
        return trimmed
    }

    /// Builds a Discord Listening activity from a playback snapshot, or returns
    /// `nil` when Rich Presence should be cleared.
    public static func make(
        from snapshot: DiscordPresenceSnapshot,
        showWhenPaused: Bool,
        showPodcastsAndRadio: Bool,
        now: Date = Date(),
        artworkURL: URL? = nil,
        displayMode: DiscordStatusDisplayMode = .song
    ) -> Self? {
        guard snapshot.isPlaying || snapshot.isPaused else { return nil }
        if snapshot.isPaused, !showWhenPaused {
            return nil
        }
        if snapshot.isPodcast || snapshot.isLiveRadio, !showPodcastsAndRadio {
            return nil
        }
        guard let titleField = clampField(snapshot.title) else { return nil }

        let fields = Self.resolveDisplayFields(
            snapshot: snapshot,
            titleField: titleField,
            displayMode: displayMode
        )
        let timestamps = Self.resolveTimestamps(snapshot: snapshot, now: now)
        let assets = Assets(
            largeImage: artworkURL?.absoluteString ?? DiscordRPCConfig.defaultLargeImageKey,
            largeText: fields.largeText,
            smallImage: snapshot.isPlaying ? DiscordRPCConfig.playingSmallImageKey : DiscordRPCConfig.pausedSmallImageKey,
            smallText: snapshot.isPlaying ? "Playing" : "Paused"
        )
        return Self(
            details: fields.details,
            state: fields.state,
            timestamps: timestamps,
            assets: assets,
            type: 2,
            statusDisplayType: fields.statusDisplayType
        )
    }

    private struct DisplayFields {
        let details: String
        let state: String?
        let largeText: String
        let statusDisplayType: Int
    }

    private static func resolveDisplayFields(
        snapshot: DiscordPresenceSnapshot,
        titleField: String,
        displayMode: DiscordStatusDisplayMode
    ) -> DisplayFields {
        let artistSource = snapshot.isLiveRadio ? (snapshot.radioStationName ?? snapshot.artist) : snapshot.artist
        let artistField = Self.clampField(artistSource)
        let albumField = Self.clampField(snapshot.album)
            ?? (snapshot.isLiveRadio ? Self.clampField(snapshot.radioStationName ?? "") : nil)

        switch displayMode {
        case .song:
            return DisplayFields(details: titleField, state: artistField, largeText: albumField ?? "Bòcan Music", statusDisplayType: 2)

        case .artist:
            return DisplayFields(
                details: titleField,
                state: artistField,
                largeText: albumField ?? "Bòcan Music",
                statusDisplayType: artistField != nil ? 1 : 2
            )

        case .album:
            let state = albumField ?? artistField
            return DisplayFields(
                details: titleField,
                state: state,
                largeText: artistField ?? albumField ?? "Bòcan Music",
                statusDisplayType: state != nil ? 1 : 2
            )

        case .songAndArtist:
            let details: String
            if artistField != nil {
                let cleanTitle = snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanArtist = artistSource.trimmingCharacters(in: .whitespacesAndNewlines)
                details = Self.clampField("\(cleanTitle) - \(cleanArtist)") ?? titleField
            } else {
                details = titleField
            }
            return DisplayFields(
                details: details,
                state: albumField ?? artistField,
                largeText: albumField ?? "Bòcan Music",
                statusDisplayType: 2
            )

        case .appName:
            return DisplayFields(details: titleField, state: artistField, largeText: albumField ?? "Bòcan Music", statusDisplayType: 0)
        }
    }

    private static func resolveTimestamps(snapshot: DiscordPresenceSnapshot, now: Date) -> Timestamps? {
        guard snapshot.isPlaying else { return nil }
        let nowMS = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        if snapshot.isLiveRadio {
            return Timestamps(start: nowMS, end: nil)
        }
        guard snapshot.duration > 0, snapshot.playbackRate > 0 else { return nil }
        let rate = Double(snapshot.playbackRate)
        let elapsedMS = Int64((max(0, snapshot.position) / rate * 1000.0).rounded())
        let remainingMS = Int64((max(0, snapshot.duration - snapshot.position) / rate * 1000.0).rounded())
        return Timestamps(start: nowMS - elapsedMS, end: nowMS + remainingMS)
    }

    /// Encodes a `SET_ACTIVITY` command JSON payload. When `activity` is `nil`,
    /// `"activity": null` is encoded explicitly so Discord clears the status.
    public static func encodeSetActivityCommand(
        pid: Int32,
        activity: Self?,
        nonce: String = UUID().uuidString
    ) throws -> Data {
        let command = SetActivityCommand(
            cmd: "SET_ACTIVITY",
            args: SetActivityArgs(pid: pid, activity: activity),
            nonce: nonce
        )
        return try JSONEncoder().encode(command)
    }
}

private struct SetActivityCommand: Encodable {
    let cmd: String
    let args: SetActivityArgs
    let nonce: String
}

private struct SetActivityArgs: Encodable {
    let pid: Int32
    let activity: DiscordActivityPayload?

    enum CodingKeys: String, CodingKey {
        case pid
        case activity
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.pid, forKey: .pid)
        if let activity = self.activity {
            try container.encode(activity, forKey: .activity)
        } else {
            try container.encodeNil(forKey: .activity)
        }
    }
}
