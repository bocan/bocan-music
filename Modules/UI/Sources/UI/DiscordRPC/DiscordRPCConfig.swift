import Foundation

// MARK: - DiscordRPCConfig

/// Configuration keys, defaults, and Application ID resolution for local
/// Discord Rich Presence.
///
/// A Discord Application ID (`client_id`) is a public numeric identifier, not a
/// secret. It is resolved in priority order:
/// 1. Optional user override saved in Settings (`discord.customClientID`).
/// 2. Build-time `Info.plist` key `BocanDiscordClientId` (from `Secrets.xcconfig`).
/// 3. Compile-time fallback constant ``defaultClientID``.
public enum DiscordRPCConfig: Sendable {
    public static let enabledKey = "discord.rpcEnabled"
    public static let showWhenPausedKey = "discord.showWhenPaused"
    public static let showPodcastsAndRadioKey = "discord.showPodcastsAndRadio"
    public static let fetchArtworkKey = "discord.fetchArtwork"
    public static let statusDisplayKey = "discord.statusDisplay"
    public static let customClientIDKey = "discord.customClientID"

    public static let infoPlistKey = "BocanDiscordClientId"
    /// Placeholder for a bundled Discord Application ID once created in the
    /// Discord Developer Portal.
    public static let defaultClientID = ""

    public static let defaultLargeImageKey = "bocan_icon"
    public static let playingSmallImageKey = "play"
    public static let pausedSmallImageKey = "pause"

    /// Trims and validates a Discord Application ID (numeric ASCII digits only).
    /// Rejects empty strings and unresolved Xcode build placeholders (`$(...)`).
    public static func sanitizedClientID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("$("),
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return trimmed
    }

    /// Returns the built-in Application ID from `Info.plist` or ``defaultClientID``.
    public static func bundledClientID(
        bundle: Bundle = .main,
        defaultID: String = Self.defaultClientID
    ) -> String? {
        let plistValue = bundle.object(forInfoDictionaryKey: Self.infoPlistKey) as? String
        return Self.sanitizedClientID(plistValue) ?? Self.sanitizedClientID(defaultID)
    }

    /// Resolves the active Discord Application ID using:
    /// Settings override -> `Info.plist` -> ``defaultClientID``.
    public static func resolveClientID(
        customOverride: String? = nil,
        bundle: Bundle = .main,
        defaultID: String = Self.defaultClientID
    ) -> String? {
        self.sanitizedClientID(customOverride)
            ?? self.bundledClientID(bundle: bundle, defaultID: defaultID)
    }
}

// MARK: - DiscordStatusDisplayMode

/// Controls what Discord displays after "Listening to" on the user's profile.
public enum DiscordStatusDisplayMode: String, CaseIterable, Sendable, Hashable {
    case song
    case artist
    case album
    case songAndArtist
    case appName
}
