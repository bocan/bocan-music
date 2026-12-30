import Library
import Persistence
import SwiftUI

// MARK: - Sidebar

/// The navigation sidebar listing Library, Recents, and Playlists sections.
///
/// Each row sends a `SidebarDestination` to `LibraryViewModel.selectDestination(_:)`.
public struct Sidebar: View {
    @ObservedObject public var vm: LibraryViewModel
    /// ADR-097: observed directly. `LibraryViewModel` does not forward the
    /// Jellyfin model's changes, so reading it through `vm` would leave the
    /// Jellyfin rows stale.
    @ObservedObject private var jellyfin: JellyfinSourceModel
    /// Extra bottom scroll clearance so the final playlist row can scroll
    /// completely above the floating playback bar.
    public var bottomClearance: CGFloat
    @Environment(\.openSettings) private var openSettings
    @Environment(\.settingsRouter) private var settingsRouter
    private var sectionVisibility = SidebarSectionVisibilityStorage()
    @AppStorage(QueuePane.showInSidePaneKey) private var showQueueInSidePane = false

    public init(vm: LibraryViewModel, bottomClearance: CGFloat = 0) {
        self.vm = vm
        self.jellyfin = vm.jellyfin
        self.bottomClearance = bottomClearance
    }

    public var body: some View {
        List(selection: Binding(
            // Downloaded is the other side of the Podcasts toolbar switch,
            // not a sidebar row of its own, so Podcasts stays lit (#651).
            get: { self.vm.selectedDestination == .podcastDownloads ? .podcasts : self.vm.selectedDestination },
            set: { newValue in
                if let dest = newValue {
                    Task { await self.vm.selectDestination(dest) }
                }
            }
        )) {
            if self.sectionVisibility.allHidden(queueInSidePane: self.showQueueInSidePane) {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(localized: "All sidebar sections are hidden.")
                            .font(Typography.footnote)
                            .foregroundStyle(Color.textTertiary)
                        Button(L10n.string("Show All Sections")) {
                            self.sectionVisibility.showAll()
                            self.showQueueInSidePane = false
                        }
                        .buttonStyle(.link)
                        .help(L10n.string("Restore every hidden section to the sidebar."))
                        .accessibilityIdentifier(A11y.SidebarSections.showAllButton)
                    }
                    .padding(.vertical, 4)
                }
            }

            if self.sectionVisibility.localLibrary {
                Section {
                    if self.vm.sectionExpansion.localLibrary {
                        self.sidebarRow(.songs, symbol: "music.note", label: L10n.string("Songs"))
                        self.sidebarRow(.albums, symbol: "square.grid.2x2", label: L10n.string("Albums"))
                        self.sidebarRow(.artists, symbol: "music.mic", label: L10n.string("Artists"))
                        self.sidebarRow(.genres, symbol: "tag", label: L10n.string("Genres"))
                        self.sidebarRow(.composers, symbol: "music.note.list", label: L10n.string("Composers"))
                        self.sidebarRow(
                            .podcasts,
                            symbol: "antenna.radiowaves.left.and.right",
                            label: L10n.string("Podcasts")
                        )
                        self.sidebarRow(
                            .radio,
                            symbol: "dot.radiowaves.left.and.right",
                            label: L10n.string("Radio")
                        )
                    }
                } header: {
                    SidebarSectionHeader(
                        title: L10n.string("Local Library"),
                        isExpanded: Binding(
                            get: { self.vm.sectionExpansion.localLibrary },
                            set: { self.vm.sectionExpansion.localLibrary = $0 }
                        ),
                        // Persistent "Add Folder" entry point, so adding music is reachable
                        // from any destination (not only the empty state / File menu) (#308).
                        action: .init(
                            title: L10n.string("Add Folder"),
                            identifier: A11y.Sidebar.addFolderButton
                        ) { Task { await self.vm.addFolderByPicker() } },
                        section: .localLibrary,
                        hiddenSections: self.sectionVisibility.hiddenSections,
                        onHideSection: { self.sectionVisibility.setVisible(false, for: .localLibrary) },
                        onShowSection: { self.sectionVisibility.setVisible(true, for: $0) },
                        onShowAllSections: { self.sectionVisibility.showAll() },
                        onOpenSidebarSettings: self.openAppearanceSettings
                    )
                }
            }

            if self.sectionVisibility.sources {
                SubsonicSidebarSection(
                    sectionExpanded: Binding(
                        get: { self.vm.sectionExpansion.sources },
                        set: { self.vm.sectionExpansion.sources = $0 }
                    ),
                    expandedServers: Binding(
                        get: { self.vm.sectionExpansion.expandedServers },
                        set: { self.vm.sectionExpansion.expandedServers = $0 }
                    ),
                    servers: self.vm.subsonicServers,
                    hiddenServers: self.vm.hiddenSubsonicServers,
                    connectionStates: self.vm.subsonicConnectionStates,
                    onAddSource: self.openAddSource,
                    onManageSources: self.openManageSources,
                    onRefreshServer: self.refreshServer,
                    onTestServerConnection: self.testServerConnection,
                    onEditServer: self.editServer,
                    onDisableServerInSidebar: self.disableServerInSidebar,
                    onEnableServerInSidebar: self.enableServerInSidebar,
                    onRemoveServer: self.removeServer,
                    extraServerRows: AnyView(self.jellyfinRows),
                    extraHiddenMenuItems: self.jellyfin.hiddenServers.isEmpty ? nil : AnyView(
                        JellyfinHiddenServerMenuItems(model: self.jellyfin, onEnable: self.enableJellyfinServerInSidebar)
                    ),
                    hasOtherServers: !self.jellyfin.servers.isEmpty,
                    hiddenSections: self.sectionVisibility.hiddenSections,
                    onHideSection: { self.sectionVisibility.setVisible(false, for: .sources) },
                    onShowSection: { self.sectionVisibility.setVisible(true, for: $0) },
                    onShowAllSections: { self.sectionVisibility.showAll() },
                    onOpenSidebarSettings: self.openAppearanceSettings
                )
            }

            if self.sectionVisibility.recents {
                Section {
                    if self.vm.sectionExpansion.recents {
                        self.sidebarRow(.recentlyAdded, symbol: "clock", label: L10n.string("Recently Added"))
                        self.sidebarRow(.recentlyPlayed, symbol: "clock.arrow.circlepath", label: L10n.string("Recently Played"))
                        self.sidebarRow(.mostPlayed, symbol: "chart.bar", label: L10n.string("Most Played"))
                        self.sidebarRow(.history, symbol: "clock.badge.checkmark", label: L10n.string("History"))
                    }
                } header: {
                    SidebarSectionHeader(
                        title: L10n.string("Recents"),
                        isExpanded: Binding(
                            get: { self.vm.sectionExpansion.recents },
                            set: { self.vm.sectionExpansion.recents = $0 }
                        ),
                        section: .recents,
                        hiddenSections: self.sectionVisibility.hiddenSections,
                        onHideSection: { self.sectionVisibility.setVisible(false, for: .recents) },
                        onShowSection: { self.sectionVisibility.setVisible(true, for: $0) },
                        onShowAllSections: { self.sectionVisibility.showAll() },
                        onOpenSidebarSettings: self.openAppearanceSettings
                    )
                }
            }

            if !self.showQueueInSidePane {
                if self.sectionVisibility.queue {
                    Section {
                        if self.vm.sectionExpansion.queue {
                            self.sidebarRow(.upNext, symbol: "list.bullet.indent", label: L10n.string("Up Next"))
                                .overlay(TrackDropTarget { ids in
                                    Task { await self.vm.addToQueue(trackIDs: ids) }
                                })
                                // ADR-006 audit L4: announce that this row is also a drop
                                // target for tracks dragged from the library.
                                .accessibilityHint(
                                    L10n.string("Shows the playback queue. Drop tracks here to add them to the end of the queue.")
                                )
                        }
                    } header: {
                        SidebarSectionHeader(
                            title: L10n.string("Queue"),
                            isExpanded: Binding(
                                get: { self.vm.sectionExpansion.queue },
                                set: { self.vm.sectionExpansion.queue = $0 }
                            ),
                            section: .queue,
                            hiddenSections: self.sectionVisibility.hiddenSections,
                            onHideSection: { self.sectionVisibility.setVisible(false, for: .queue) },
                            onShowSection: { self.sectionVisibility.setVisible(true, for: $0) },
                            onShowAllSections: { self.sectionVisibility.showAll() },
                            onOpenSidebarSettings: self.openAppearanceSettings
                        )
                    }
                }
            }

            if self.sectionVisibility.playlists {
                PlaylistSidebarSection(
                    vm: self.vm.playlistSidebar,
                    smartPlaylistService: self.vm.smartPlaylistService,
                    hiddenSections: self.sectionVisibility.hiddenSections,
                    onHideSection: { self.sectionVisibility.setVisible(false, for: .playlists) },
                    onShowSection: { self.sectionVisibility.setVisible(true, for: $0) },
                    onShowAllSections: { self.sectionVisibility.showAll() },
                    onOpenSidebarSettings: self.openAppearanceSettings
                )
            }

            if self.bottomClearance > 0 {
                Color.clear
                    .frame(height: self.bottomClearance)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: Theme.sidebarMinWidth)
        .accessibilityIdentifier(A11y.Sidebar.list)
        // Playlist-sidebar presentation modifiers MUST live here on the
        // enclosing `List` rather than on `PlaylistSidebarSection` itself —
        // SwiftUI replicates modifiers placed on a `Section` once per row,
        // which caused the new-name sheet to flicker N times.
        .playlistSidebarPresentations(
            vm: self.vm.playlistSidebar,
            smartPlaylistService: self.vm.smartPlaylistService
        )
        .confirmationDialog(
            self.vm.subsonicServerPendingRemoval.map { L10n.string("Remove \u{201C}\($0.name)\u{201D}?") } ?? L10n.string("Remove Server?"),
            isPresented: Binding(
                get: { self.vm.subsonicServerPendingRemoval != nil },
                set: {
                    if !$0 {
                        self.vm.subsonicServerPendingRemoval = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: self.vm.subsonicServerPendingRemoval
        ) { server in
            Button(L10n.string("Remove Server"), role: .destructive) {
                Task { await self.vm.confirmRemoveSubsonicServer(server) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(localized: "This removes the server and its saved credentials from this Mac. Your music on the server isn't affected.")
        }
        .confirmationDialog(
            self.jellyfin.serverPendingRemoval.map { L10n.string("Remove \u{201C}\($0.name)\u{201D}?") } ?? L10n.string("Remove Server?"),
            isPresented: Binding(
                get: { self.jellyfin.serverPendingRemoval != nil },
                set: {
                    if !$0 {
                        self.jellyfin.serverPendingRemoval = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: self.jellyfin.serverPendingRemoval
        ) { server in
            Button(L10n.string("Remove Server"), role: .destructive) {
                Task { await self.jellyfin.confirmRemoveServer(server) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(localized: "This removes the server and its saved credentials from this Mac. Your music on the server isn't affected.")
        }
    }

    // MARK: - Jellyfin rows (ADR-097)

    private var jellyfinRows: some View {
        JellyfinSidebarRows(
            model: self.jellyfin,
            expandedServers: Binding(
                get: { self.vm.sectionExpansion.expandedServers },
                set: { self.vm.sectionExpansion.expandedServers = $0 }
            ),
            firstShortcutIndex: self.vm.subsonicServers.count,
            onRefreshServer: { _ in Task { await self.jellyfin.reloadServers() } },
            onTestServerConnection: { id in Task { await self.jellyfin.retryConnection(serverID: id) } },
            onEditServer: self.editServer,
            onDisableServerInSidebar: { id in
                Task { await self.jellyfin.setServerSidebarVisible(id: id, visible: false) }
            },
            onRemoveServer: { server in
                // Stage the server for the confirm dialog, as the Subsonic rows do (#306).
                self.jellyfin.serverPendingRemoval = server
            }
        )
    }

    private func enableJellyfinServerInSidebar(_ id: UUID) {
        Task { await self.jellyfin.setServerSidebarVisible(id: id, visible: true) }
    }

    // MARK: - Row builder

    private func openAddSource() {
        self.settingsRouter?.open(.sources)
        self.openSettings()
    }

    private func openManageSources() {
        self.openAddSource()
    }

    private func openAppearanceSettings() {
        self.settingsRouter?.open(.appearance)
        self.openSettings()
    }

    private func refreshServer(_: UUID) {
        Task { await self.vm.reloadSubsonicServers() }
    }

    private func testServerConnection(_ id: UUID) {
        Task { await self.vm.retrySubsonicConnection(serverID: id) }
    }

    private func editServer(_ id: UUID) {
        self.settingsRouter?.open(.sources, serverID: id)
        self.openSettings()
    }

    private func disableServerInSidebar(_ id: UUID) {
        Task { await self.vm.setSubsonicServerSidebarVisible(id: id, visible: false) }
    }

    private func enableServerInSidebar(_ id: UUID) {
        Task { await self.vm.setSubsonicServerSidebarVisible(id: id, visible: true) }
    }

    private func removeServer(_ server: SubsonicSidebarServer) {
        // Stage the server for a confirm-delete dialog rather than navigating
        // to Settings — the destructive role now performs a real removal (#306).
        self.vm.subsonicServerPendingRemoval = server
    }

    private func sidebarRow(_ dest: SidebarDestination, symbol: String, label: String) -> some View {
        Label(label, systemImage: symbol)
            .font(Typography.body)
            .tag(dest)
            .accessibilityLabel(label)
            // Without an explicit identifier the tag-selected List rows do
            // not surface as addressable accessibility elements at all
            // (they were absent from the AX tree, so VoiceOver and the E2E
            // menu crawl alike could not reach them). ADR-081.
            .accessibilityIdentifier(Self.rowIdentifier(for: dest))
    }

    /// Stable A11y identifier for a fixed sidebar destination row.
    private static func rowIdentifier(for dest: SidebarDestination) -> String {
        switch dest {
        case .songs:
            A11y.Sidebar.songs

        case .albums:
            A11y.Sidebar.albums

        case .artists:
            A11y.Sidebar.artists

        case .genres:
            A11y.Sidebar.genres

        case .composers:
            A11y.Sidebar.composers

        case .recentlyAdded:
            A11y.Sidebar.recentlyAdded

        case .recentlyPlayed:
            A11y.Sidebar.recentlyPlayed

        case .mostPlayed:
            A11y.Sidebar.mostPlayed

        case .history:
            A11y.Sidebar.history

        case .upNext:
            A11y.Sidebar.upNext

        case .radio:
            A11y.Sidebar.radio

        case .podcasts:
            A11y.Sidebar.podcasts

        default:
            A11y.Sidebar.sidebar
        }
    }

    private func folderRow(_ root: LibraryRoot) -> some View {
        Label {
            Text(URL(fileURLWithPath: root.path).lastPathComponent)
                .font(Typography.body)
                .lineLimit(1)
        } icon: {
            Image(systemName: "folder")
        }
        .help(root.path)
        .contextMenu {
            Button(L10n.string("Remove from Library"), role: .destructive) {
                if let id = root.id {
                    Task { await self.vm.removeRoot(id: id) }
                }
            }
        }
    }
}
