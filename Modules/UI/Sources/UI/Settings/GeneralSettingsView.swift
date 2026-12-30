import SwiftUI
import UserNotifications

// MARK: - GeneralSettingsView

public struct GeneralSettingsView: View {
    @AppStorage("general.launchAtLogin") private var launchAtLogin = false
    @AppStorage("general.showNotifications") private var showNotifications = false
    @AppStorage("ui.windowMode.restoresLastMode") private var restoresLastMode = true
    @AppStorage("general.showAlbumArtInDock") private var showAlbumArtInDock = true
    @AppStorage("general.showPlaybackBadge") private var showPlaybackBadge = true
    @AppStorage("general.showDockProgress") private var showDockProgress = true
    @AppStorage(DiscordRPCConfig.enabledKey) private var discordRPCEnabled = false
    @AppStorage(DiscordRPCConfig.showWhenPausedKey) private var discordRPCShowWhenPaused = false
    @AppStorage(DiscordRPCConfig.showPodcastsAndRadioKey) private var discordRPCShowPodcastsAndRadio = true
    @AppStorage(DiscordRPCConfig.fetchArtworkKey) private var discordFetchArtwork = false
    @AppStorage(DiscordRPCConfig.statusDisplayKey) private var discordStatusDisplay = DiscordStatusDisplayMode.song.rawValue
    @AppStorage(DiscordRPCConfig.customClientIDKey) private var discordCustomClientID = ""
    @Environment(\.menuBarExtraEnabled) private var showMenuBarExtra

    public init() {}

    public var body: some View {
        Form {
            Section(L10n.string("Startup")) {
                Toggle(L10n.string("Launch Bòcan at login"), isOn: self.$launchAtLogin)
                    .accessibilityIdentifier(A11y.SettingsIDs.launchAtLogin)
                    .help(L10n.string("Register Bòcan as a macOS login item."))
                Toggle(L10n.string("Restore last window mode on launch"), isOn: self.$restoresLastMode)
                    .accessibilityIdentifier(A11y.SettingsIDs.restoreWindowMode)
                    .help(L10n.string("Reopens the Mini Player on launch if it was open when you last quit."))
            }

            Section(L10n.string("Menu Bar")) {
                Toggle(L10n.string("Show Bòcan in menu bar"), isOn: self.showMenuBarExtra)
                    .accessibilityIdentifier(A11y.SettingsIDs.menuBarExtra)
                    .help(L10n.string("Adds a menu bar icon with playback controls, so Bòcan stays reachable with its window closed."))
            }

            Section(L10n.string("Dock")) {
                Toggle(L10n.string("Show album art as Dock icon while playing"), isOn: self.$showAlbumArtInDock)
                    .accessibilityIdentifier(A11y.SettingsIDs.dockAlbumArt)
                    .help(L10n.string("Replaces the Dock icon with the current track's cover art while something is playing."))
                Toggle(L10n.string("Show playback state badge on Dock icon"), isOn: self.$showPlaybackBadge)
                    .accessibilityIdentifier(A11y.SettingsIDs.dockBadge)
                    .help(L10n.string(
                        "Displays a small play ▶ or pause ‖ badge on the Dock icon so you can see playback state at a glance."
                    ))
                Toggle(L10n.string("Show progress bar on Dock icon"), isOn: self.$showDockProgress)
                    .accessibilityIdentifier(A11y.SettingsIDs.dockProgress)
                    .help(L10n.string("Shows a thin progress bar along the bottom of the Dock icon while a track is playing."))
            }

            Section(L10n.string("Notifications")) {
                Toggle(L10n.string("Show track-change notifications"), isOn: self.$showNotifications)
                    .accessibilityIdentifier(A11y.SettingsIDs.trackNotifications)
                    .help(L10n.string("Announces each new track. macOS asks permission the first time you switch this on."))
                    .onChange(of: self.showNotifications) { _, enabled in
                        if enabled {
                            self.requestNotificationAuth()
                        }
                    }
                Text(localized: "Notifications only appear when Bòcan is not in the foreground.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.string("Discord")) {
                Toggle(L10n.string("Share listening status with Discord"), isOn: self.$discordRPCEnabled)
                    .accessibilityIdentifier(A11y.SettingsIDs.discordRPCEnabled)
                    .help(L10n.string("Displays the current track in your Discord profile using the local Discord desktop app."))

                if self.discordRPCEnabled {
                    Toggle(L10n.string("Keep status visible while paused"), isOn: self.$discordRPCShowWhenPaused)
                        .accessibilityIdentifier(A11y.SettingsIDs.discordRPCShowWhenPaused)
                        .help(L10n.string("Shows the track with a paused badge instead of clearing your Discord status."))
                    Toggle(L10n.string("Include podcasts and radio"), isOn: self.$discordRPCShowPodcastsAndRadio)
                        .accessibilityIdentifier(A11y.SettingsIDs.discordRPCShowPodcastsAndRadio)
                        .help(L10n.string("Shares podcast episodes and live radio stations with Discord."))
                    Toggle(L10n.string("Show album art"), isOn: self.$discordFetchArtwork)
                        .accessibilityIdentifier(A11y.SettingsIDs.discordRPCFetchArtwork)
                        .help(L10n.string("Sends artist, album, and title to MusicBrainz and iTunes Search to find a cover URL."))
                    Picker(L10n.string("Listening to"), selection: self.$discordStatusDisplay) {
                        Text(localized: "Song").tag(DiscordStatusDisplayMode.song.rawValue)
                        Text(localized: "Artist").tag(DiscordStatusDisplayMode.artist.rawValue)
                        Text(localized: "Album").tag(DiscordStatusDisplayMode.album.rawValue)
                        Text(localized: "Song & Artist").tag(DiscordStatusDisplayMode.songAndArtist.rawValue)
                        Text(localized: "App Name").tag(DiscordStatusDisplayMode.appName.rawValue)
                    }
                    .accessibilityIdentifier(A11y.SettingsIDs.discordRPCStatusDisplay)
                    .help(L10n.string("Choose what appears after \"Listening to\" in your Discord status."))
                    TextField(
                        L10n.string("Application ID"),
                        text: self.$discordCustomClientID,
                        prompt: Text(
                            DiscordRPCConfig.bundledClientID() != nil
                                ? L10n.string("Using built-in ID (optional override)")
                                : L10n.string("Paste Discord Application ID")
                        )
                    )
                    .accessibilityIdentifier(A11y.SettingsIDs.discordRPCCustomClientID)
                    .help(L10n.string("Numeric Discord Application ID. Leave blank to use the built-in ID."))
                }

                if self.discordRPCEnabled,
                   DiscordRPCConfig.resolveClientID(customOverride: self.discordCustomClientID) == nil {
                    Text(localized: "No Discord Application ID is configured yet. Paste your numeric ID above to start sharing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if self.discordRPCEnabled, self.discordFetchArtwork {
                    Text(
                        localized: """
                        Connects to the local Discord desktop app on this Mac. \
                        Looks up cover art by sending artist, album, and title to MusicBrainz \
                        and iTunes Search.
                        """
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(
                        localized: """
                        Bòcan sends updates only to the local Discord desktop app. \
                        Album art lookup is off, so no track information is sent to \
                        MusicBrainz or iTunes Search.
                        """
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.string("General"))
    }

    private func requestNotificationAuth() {
        Task {
            // Denied and errored are indistinguishable without this, so a
            // failing request looks exactly like a user saying no (#491).
            _ = await recoveredRead("notifications.authRequest.failed") {
                try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
            }
        }
    }
}
