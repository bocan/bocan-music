import AppKit
import SwiftUI

// MARK: - SettingsScene

/// Top-level `Settings` scene content.
///
/// Sidebar-style navigation (à la macOS System Settings), grouped into sections
/// so related panes — notably the audio panes (Equaliser / Effects / ReplayGain)
/// under "Playback" — read as a set rather than 14 flat tabs (#305). About is
/// intentionally absent — it is reached via the standard "Bòcan → About" menu.
///
/// Deep-links from elsewhere (sidebar buttons, menu items) navigate via the
/// injected ``SettingsRouter``, whose pending request survives until this scene
/// appears — so opening Settings directly to a page is reliable on first open.
public struct SettingsScene: View {
    @State private var selection: SettingsPage = .general
    private let router: SettingsRouter
    private let scrobbleViewModel: ScrobbleSettingsViewModel?
    private let backupViewModel: BackupSettingsViewModel
    private let subsonicViewModel: SubsonicSettingsViewModel?
    private let jellyfinViewModel: JellyfinSettingsViewModel?
    private let phoneSyncViewModel: PhoneSyncViewModel?
    /// Which kind of server the Sources page shows (ADR-097). `@State`, seeded
    /// from the router's pending server id, never `@AppStorage`.
    @State private var sourcesKind: SourcesKind = .subsonic

    public init(
        router: SettingsRouter,
        backupViewModel: BackupSettingsViewModel,
        scrobbleViewModel: ScrobbleSettingsViewModel? = nil,
        subsonicViewModel: SubsonicSettingsViewModel? = nil,
        jellyfinViewModel: JellyfinSettingsViewModel? = nil,
        phoneSyncViewModel: PhoneSyncViewModel? = nil
    ) {
        self.router = router
        self.scrobbleViewModel = scrobbleViewModel
        self.backupViewModel = backupViewModel
        self.subsonicViewModel = subsonicViewModel
        self.jellyfinViewModel = jellyfinViewModel
        self.phoneSyncViewModel = phoneSyncViewModel
    }

    private var sections: [SettingsSection] {
        SettingsSection.sidebar(includeScrobble: self.scrobbleViewModel != nil)
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: self.$selection) {
                ForEach(self.sections) { section in
                    Section {
                        ForEach(section.pages, id: \.self) { page in
                            Label(page.title, systemImage: page.systemImage)
                                .tag(page)
                                .accessibilityIdentifier(A11y.SettingsIDs.sidebarRow(page.rawValue))
                        }
                    } header: {
                        if let title = section.title {
                            Text(title)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 260)
        } detail: {
            self.detail(for: self.selection)
                .scrollContentBackground(.hidden)
                .navigationTitle(self.selection.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 460)
        .background(SettingsWindowSetup().frame(width: 0, height: 0).allowsHitTesting(false))
        .background(WindowSignpostBracket(name: "ui.settingsSession"))
        .onAppear { self.consumePendingNavigation() }
        .onChange(of: self.router.pendingPage) { _, _ in self.consumePendingNavigation() }
    }

    /// Navigate to any page the router has queued, then clear the request so it
    /// doesn't re-fire. Runs on appear (first open) and on change (already open).
    private func consumePendingNavigation() {
        guard let page = self.router.pendingPage else { return }
        self.selection = page
        if page == .sources, let id = self.router.pendingServerID {
            Task { await self.selectSource(id) }
        }
        self.router.pendingPage = nil
        self.router.pendingServerID = nil
    }

    /// Opens the editor for server `id`: the Jellyfin one when the id is a
    /// Jellyfin server, the Subsonic one otherwise.
    private func selectSource(_ id: UUID) async {
        if let jellyfin = self.jellyfinViewModel {
            await jellyfin.reload()
            let kind = SourcesKind.kind(forServer: id, jellyfinServerIDs: jellyfin.servers.map(\.id))
            if kind == .jellyfin {
                self.sourcesKind = .jellyfin
                jellyfin.selectServer(id)
                return
            }
        }
        self.sourcesKind = .subsonic
        if let subsonic = self.subsonicViewModel {
            await subsonic.selectServer(id)
        }
    }

    @ViewBuilder
    private func detail(for tab: SettingsPage) -> some View {
        switch tab {
        case .general:
            GeneralSettingsView()

        case .library:
            LibrarySettingsView()

        case .sources:
            SourcesSettingsPage(
                kind: self.$sourcesKind,
                subsonicViewModel: self.subsonicViewModel,
                jellyfinViewModel: self.jellyfinViewModel
            )

        case .playback:
            PlaybackSettingsView()

        case .equaliser:
            EQSettingsView()

        case .effects:
            EffectsSettingsView()

        case .replayGain:
            ReplayGainSettingsTabView()

        case .appearance:
            AppearanceSettingsView()

        case .advanced:
            AdvancedSettingsView(backupVM: self.backupViewModel)

        case .lyrics:
            LyricsSettingsView()

        case .visualizer:
            VisualizerSettingsView()

        case .smartPlaylists:
            SmartPlaylistsSettingsView()

        case .scrobble:
            if let scrobbleViewModel = self.scrobbleViewModel {
                ScrobbleSettingsView(viewModel: scrobbleViewModel)
            }

        case .diagnostics:
            DiagnosticsSettingsView()

        case .podcasts:
            PodcastSettingsView()

        case .phoneSync:
            self.phoneSyncDetail
        }
    }

    @ViewBuilder
    private var phoneSyncDetail: some View {
        if let phoneSyncViewModel = self.phoneSyncViewModel {
            PhoneSyncSettingsView(viewModel: phoneSyncViewModel)
        } else {
            ContentUnavailableView(
                L10n.string("Phone Sync Unavailable"),
                systemImage: "iphone.slash",
                description: Text(localized: "Phone Sync can't be configured right now.")
            )
        }
    }
}

// MARK: - SettingsSection

/// A labelled group of pages in the Settings sidebar. A `nil` title renders an
/// unlabelled top section (matching macOS System Settings).
struct SettingsSection: Identifiable {
    let title: String?
    let pages: [SettingsPage]
    var id: String {
        self.title ?? "_top"
    }

    /// The ordered sidebar sections. Sources is always present so a first-timer
    /// can find server setup; Scrobbling appears only when its provider exists.
    /// The audio panes (Equaliser/Effects/ReplayGain) are grouped under Playback
    /// rather than left as loose top-level tabs (#305).
    static func sidebar(includeScrobble: Bool) -> [Self] {
        var advanced: [SettingsPage] = []
        if includeScrobble {
            advanced.append(.scrobble)
        }
        advanced.append(contentsOf: [.advanced, .diagnostics])
        return [
            Self(title: nil, pages: [.general, .appearance]),
            Self(title: L10n.string("Library"), pages: [.library, .sources, .smartPlaylists, .podcasts, .phoneSync]),
            Self(title: L10n.string("Playback"), pages: [.playback, .equaliser, .effects, .replayGain]),
            Self(title: L10n.string("Now Playing"), pages: [.lyrics, .visualizer]),
            Self(title: L10n.string("Advanced"), pages: advanced),
        ]
    }
}

// MARK: - SettingsPage presentation

extension SettingsPage {
    var title: String {
        switch self {
        case .general:
            L10n.string("General")

        case .library:
            L10n.string("Library")

        case .sources:
            L10n.string("Sources")

        case .playback:
            L10n.string("Playback")

        case .equaliser:
            L10n.string("Equaliser")

        case .effects:
            L10n.string("Effects")

        case .replayGain:
            L10n.string("ReplayGain")

        case .appearance:
            L10n.string("Appearance")

        case .advanced:
            L10n.string("Advanced")

        case .lyrics:
            L10n.string("Lyrics")

        case .visualizer:
            L10n.string("Visualizer")

        case .smartPlaylists:
            L10n.string("Smart Playlists")

        case .scrobble:
            L10n.string("Scrobbling")

        case .diagnostics:
            L10n.string("Diagnostics")

        case .podcasts:
            L10n.string("Podcasts")

        case .phoneSync:
            L10n.string("Phone Sync")
        }
    }

    var systemImage: String {
        switch self {
        case .general:
            "gear"

        case .library:
            "music.note.list"

        case .sources:
            "server.rack"

        case .playback:
            "play.circle"

        case .equaliser:
            "slider.vertical.3"

        case .effects:
            "waveform.badge.magnifyingglass"

        case .replayGain:
            "chart.bar.fill"

        case .appearance:
            "paintpalette"

        case .advanced:
            "wrench.and.screwdriver"

        case .lyrics:
            "text.quote"

        case .visualizer:
            "waveform"

        case .smartPlaylists:
            "sparkles"

        case .scrobble:
            "dot.radiowaves.left.and.right"

        case .diagnostics:
            "stethoscope"

        case .podcasts:
            "antenna.radiowaves.left.and.right"

        case .phoneSync:
            "iphone.and.arrow.forward"
        }
    }
}

// MARK: - SettingsWindowSetup

/// Configures the Settings `NSWindow` for macOS 26 unified Liquid Glass chrome
/// with a spacious titlebar and active minimize/zoom controls.
private struct SettingsWindowSetup: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsWindowConfiguratorView {
        SettingsWindowConfiguratorView()
    }

    func updateNSView(_ nsView: SettingsWindowConfiguratorView, context: Context) {}
}

private final class SettingsWindowConfiguratorView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = self.window else { return }
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.styleMask.insert([.miniaturizable, .resizable, .fullSizeContentView])
    }
}
