import Foundation

/// Accessibility identifiers for Discord Rich Presence settings. They live in
/// their own file because `A11yIdentifiers.swift` is at its line limit.
public extension A11y.SettingsIDs {
    /// Toggle enabling Discord Rich Presence in Settings, General.
    static let discordRPCEnabled = "settings.general.discordRPCEnabled"
    /// Toggle controlling whether paused playback is shown in Discord.
    static let discordRPCShowWhenPaused = "settings.general.discordRPCShowWhenPaused"
    /// Toggle controlling whether podcasts and radio are shown in Discord.
    static let discordRPCShowPodcastsAndRadio = "settings.general.discordRPCShowPodcastsAndRadio"
    /// Toggle enabling album cover URL lookup for Discord Rich Presence.
    static let discordRPCFetchArtwork = "settings.general.discordRPCFetchArtwork"
    /// Picker controlling which status text Discord displays.
    static let discordRPCStatusDisplay = "settings.general.discordRPCStatusDisplay"
    /// Field for an optional custom Discord Application ID.
    static let discordRPCCustomClientID = "settings.general.discordRPCCustomClientID"
}
