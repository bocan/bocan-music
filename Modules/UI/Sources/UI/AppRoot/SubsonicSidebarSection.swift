import SwiftUI

// MARK: - SubsonicSidebarSection

/// Renders the "Sources" sidebar section: one collapsible top-level
/// disclosure containing one further disclosure per Subsonic server. Each
/// server expands into the standard Songs / Albums / Artists / Genres rows.
///
/// The actual destination views land in ADR-035 step 10; step 9 only wires
/// the structure, selection tagging, and persisted expand/collapse.
public struct SubsonicSidebarSection: View {
    @Binding public var sectionExpanded: Bool
    @Binding public var expandedServers: Set<UUID>
    public let servers: [SubsonicSidebarServer]
    public let hiddenServers: [SubsonicSidebarServer]
    public let connectionStates: [UUID: SubsonicSidebarConnectionState]
    public var onAddSource: (() -> Void)?
    public var onManageSources: (() -> Void)?
    public var onRefreshServer: ((UUID) -> Void)?
    public var onTestServerConnection: ((UUID) -> Void)?
    public var onEditServer: ((UUID) -> Void)?
    public var onDisableServerInSidebar: ((UUID) -> Void)?
    public var onEnableServerInSidebar: ((UUID) -> Void)?
    public var onRemoveServer: ((SubsonicSidebarServer) -> Void)?
    /// ADR-097: further server rows, drawn under the Subsonic ones (the Jellyfin servers).
    public var extraServerRows: AnyView?
    /// ADR-097: further "Show ..." items for the Hidden Sources menu. `nil` when there are none.
    public var extraHiddenMenuItems: AnyView?
    /// ADR-097: `true` when servers of another kind exist, so the empty-state button stays hidden.
    public var hasOtherServers: Bool
    /// Hidden top-level sidebar sections for the header's restore submenu.
    public var hiddenSections: [SidebarSection]
    /// Called when the user hides the Sources section from its header menu.
    public var onHideSection: (() -> Void)?
    /// Called when the user restores a single hidden section from the header menu.
    public var onShowSection: ((SidebarSection) -> Void)?
    /// Called when the user chooses to restore every hidden sidebar section.
    public var onShowAllSections: (() -> Void)?
    /// Called when the user opens Sidebar Settings from the header menu.
    public var onOpenSidebarSettings: (() -> Void)?

    public init(
        sectionExpanded: Binding<Bool>,
        expandedServers: Binding<Set<UUID>>,
        servers: [SubsonicSidebarServer],
        hiddenServers: [SubsonicSidebarServer] = [],
        connectionStates: [UUID: SubsonicSidebarConnectionState] = [:],
        onAddSource: (() -> Void)? = nil,
        onManageSources: (() -> Void)? = nil,
        onRefreshServer: ((UUID) -> Void)? = nil,
        onTestServerConnection: ((UUID) -> Void)? = nil,
        onEditServer: ((UUID) -> Void)? = nil,
        onDisableServerInSidebar: ((UUID) -> Void)? = nil,
        onEnableServerInSidebar: ((UUID) -> Void)? = nil,
        onRemoveServer: ((SubsonicSidebarServer) -> Void)? = nil,
        extraServerRows: AnyView? = nil,
        extraHiddenMenuItems: AnyView? = nil,
        hasOtherServers: Bool = false,
        hiddenSections: [SidebarSection] = [],
        onHideSection: (() -> Void)? = nil,
        onShowSection: ((SidebarSection) -> Void)? = nil,
        onShowAllSections: (() -> Void)? = nil,
        onOpenSidebarSettings: (() -> Void)? = nil
    ) {
        self._sectionExpanded = sectionExpanded
        self._expandedServers = expandedServers
        self.servers = servers
        self.hiddenServers = hiddenServers
        self.connectionStates = connectionStates
        self.onAddSource = onAddSource
        self.onManageSources = onManageSources
        self.onRefreshServer = onRefreshServer
        self.onTestServerConnection = onTestServerConnection
        self.onEditServer = onEditServer
        self.onDisableServerInSidebar = onDisableServerInSidebar
        self.onEnableServerInSidebar = onEnableServerInSidebar
        self.onRemoveServer = onRemoveServer
        self.extraServerRows = extraServerRows
        self.extraHiddenMenuItems = extraHiddenMenuItems
        self.hasOtherServers = hasOtherServers
        self.hiddenSections = hiddenSections
        self.onHideSection = onHideSection
        self.onShowSection = onShowSection
        self.onShowAllSections = onShowAllSections
        self.onOpenSidebarSettings = onOpenSidebarSettings
    }

    public var body: some View {
        Section {
            if self.sectionExpanded {
                if self.servers.isEmpty, !self.hasOtherServers {
                    // Tappable empty-state CTA so a first-time user can find server
                    // setup without discovering the header "+" (#309). Falls back to
                    // a plain label only if no add handler was injected.
                    if let onAddSource {
                        Button { onAddSource() } label: {
                            Label(L10n.string("Add a Server\u{2026}"), systemImage: "plus.circle")
                                .font(Typography.body)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Connect a Subsonic-compatible music server"))
                        .accessibilityIdentifier(A11y.SourcesSidebar.emptyStateAddButton)
                    } else {
                        Text(localized: "No sources yet")
                            .font(Typography.footnote)
                            .foregroundStyle(Color.textTertiary)
                            .padding(.vertical, 2)
                            .accessibilityLabel(L10n.string("No Subsonic sources configured"))
                    }
                } else {
                    ForEach(Array(self.servers.enumerated()), id: \.element.id) { index, server in
                        self.serverRows(for: server, shortcutIndex: index)
                    }
                }
                self.extraServerRows
            }
        } header: {
            self.sourcesHeader
        }
    }

    /// The Sources header: title, collapse chevron and "+", announced as one
    /// element with named actions (see ``SidebarHeaderAccessibility``, #596).
    @ViewBuilder
    private var sourcesHeader: some View {
        let header = HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { self.sectionExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(localized: "Sources")
                    Image(systemName: self.sectionExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .help(self.sectionExpanded ? L10n.string("Collapse Sources") : L10n.string("Expand Sources"))
            .accessibilityLabel(self.sectionExpanded ? L10n.string("Collapse Sources") : L10n.string("Expand Sources"))
            .accessibilityValue(self.sectionExpanded ? L10n.string("Expanded") : L10n.string("Collapsed"))

            Spacer()

            if let onAddSource {
                Button { onAddSource() } label: {
                    Image(systemName: "plus")
                        .font(Typography.footnote)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(L10n.string("Add a new source server"))
                .accessibilityLabel(L10n.string("Add Source"))
                .accessibilityIdentifier(A11y.SourcesSidebar.addButton)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            self.sourcesContextMenu
        }
        .sidebarHeaderAccessibility(title: L10n.string("Sources"), isExpanded: self.sectionExpanded) {
            withAnimation(.easeInOut(duration: 0.2)) { self.sectionExpanded.toggle() }
        }

        if let onAddSource {
            header.accessibilityAction(named: L10n.string("Add Source")) { onAddSource() }
        } else {
            header
        }
    }

    @ViewBuilder
    private var sourcesContextMenu: some View {
        let hasHiddenSources = (!self.hiddenServers.isEmpty || self.extraHiddenMenuItems != nil)
            && self.onEnableServerInSidebar != nil

        if let onAddSource {
            Button(L10n.string("Add Server")) { onAddSource() }
        }
        if let onManageSources {
            Button(L10n.string("Manage Sources")) { onManageSources() }
        }
        if hasHiddenSources, let onEnableServerInSidebar {
            Divider()
            Menu(L10n.string("Hidden Sources")) {
                ForEach(self.hiddenServers, id: \.id) { server in
                    Button(L10n.string("Show \"\(server.name)\"")) {
                        onEnableServerInSidebar(server.id)
                    }
                }
                self.extraHiddenMenuItems
            }
        }
        if let onHideSection {
            if self.onAddSource != nil || self.onManageSources != nil || hasHiddenSources {
                Divider()
            }
            SidebarSectionVisibilityMenu(
                section: .sources,
                hiddenSections: self.hiddenSections,
                onHide: onHideSection,
                onShow: { self.onShowSection?($0) },
                onShowAll: { self.onShowAllSections?() },
                onCustomize: self.onOpenSidebarSettings
            )
        }
    }

    @ViewBuilder
    private func serverRows(for server: SubsonicSidebarServer, shortcutIndex: Int) -> some View {
        let binding = Binding<Bool>(
            get: { self.expandedServers.contains(server.id) },
            set: { newValue in
                if newValue {
                    self.expandedServers.insert(server.id)
                } else {
                    self.expandedServers.remove(server.id)
                }
            }
        )
        let state = self.connectionStates[server.id] ?? .unknown

        self.disclosureButton(for: server, binding: binding, state: state, shortcutIndex: shortcutIndex)

        if binding.wrappedValue {
            self.row(.subsonicSongs(server.id), symbol: "music.note", label: L10n.string("Songs"))
            self.row(.subsonicAlbums(server.id), symbol: "square.grid.2x2", label: L10n.string("Albums"))
            self.row(.subsonicArtists(server.id), symbol: "music.mic", label: L10n.string("Artists"))
            self.row(.subsonicGenres(server.id), symbol: "tag", label: L10n.string("Genres"))
            self.row(.subsonicPlaylists(server.id), symbol: "music.note.list", label: L10n.string("Playlists"))
            self.row(.subsonicStarred(server.id), symbol: "star", label: L10n.string("Starred"))
            self.row(.subsonicRandom(server.id), symbol: "shuffle", label: L10n.string("Random"))
            self.row(.subsonicRecentlyAdded(server.id), symbol: "clock.badge.checkmark", label: L10n.string("Recently Added"))
            self.row(.subsonicMostPlayed(server.id), symbol: "chart.line.uptrend.xyaxis", label: L10n.string("Most Played"))
            if server.supportsInternetRadio {
                self.row(.subsonicInternetRadio(server.id), symbol: "dot.radiowaves.left.and.right", label: L10n.string("Internet Radio"))
            }
            if server.supportsPodcasts {
                self.row(.subsonicPodcasts(server.id), symbol: "antenna.radiowaves.left.and.right", label: L10n.string("Podcasts"))
            }
            if server.supportsBookmarks {
                self.row(.subsonicBookmarks(server.id), symbol: "bookmark", label: L10n.string("Bookmarks"))
            }
        }
    }

    private func disclosureButton(
        for server: SubsonicSidebarServer,
        binding: Binding<Bool>,
        state: SubsonicSidebarConnectionState,
        shortcutIndex: Int
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { binding.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: binding.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.textTertiary)
                    .frame(width: 10)
                Image(systemName: "server.rack")
                    .frame(width: 16)
                Text(server.name)
                    .font(Typography.body)
                    .lineLimit(1)
                Spacer(minLength: 4)
                SubsonicStatusDot(state: state)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("\(server.name) — \(state.displayLabel)"))
        .accessibilityLabel(server.name)
        .accessibilityValue(L10n.string(
            "\(state.displayLabel). \(binding.wrappedValue ? L10n.string("Expanded") : L10n.string("Collapsed"))"
        ))
        .modifier(SourceServerShortcut(index: shortcutIndex))
        .contextMenu { self.serverContextMenu(for: server) }
    }

    @ViewBuilder
    private func serverContextMenu(for server: SubsonicSidebarServer) -> some View {
        if let onRefreshServer {
            Button(L10n.string("Refresh")) { onRefreshServer(server.id) }
        }
        if let onTestServerConnection {
            Button(L10n.string("Test Connection")) { onTestServerConnection(server.id) }
        }
        if let onEditServer {
            Button(L10n.string("Edit…")) { onEditServer(server.id) }
        }
        if let onDisableServerInSidebar {
            Divider()
            Button(L10n.string("Disable in Sidebar")) { onDisableServerInSidebar(server.id) }
        }
        if let onRemoveServer {
            Divider()
            // Opens a confirm-delete dialog (the "…" + destructive role are now
            // honest: this really removes the server, not just navigates) (#306).
            Button(L10n.string("Remove…"), role: .destructive) { onRemoveServer(server) }
        }
    }

    private func row(_ dest: SidebarDestination, symbol: String, label: String) -> some View {
        Label(label, systemImage: symbol)
            .font(Typography.body)
            .padding(.leading, 18)
            .tag(dest)
            .accessibilityLabel(label)
    }
}

// MARK: - SidebarSectionHeader

/// Click-to-collapse header used by every top-level sidebar section that
/// participates in `SidebarSectionExpansion`. Matches the visual idiom of
/// the existing Playlists header (chevron + label).
///
/// Pass an `action` to surface a trailing "+" affordance and a matching
/// context-menu item (e.g. the Local Library header's persistent "Add Folder",
/// mirroring the Sources header's "Add Source") (#308).
struct SidebarSectionHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    /// Optional trailing-action affordance.
    var action: Action?
    var section: SidebarSection?
    var hiddenSections: [SidebarSection]
    var onHideSection: (() -> Void)?
    var onShowSection: ((SidebarSection) -> Void)?
    var onShowAllSections: (() -> Void)?
    var onOpenSidebarSettings: (() -> Void)?

    /// A trailing "+" button plus its labels, shown when supplied.
    struct Action {
        let title: String
        let identifier: String?
        let perform: () -> Void
    }

    init(
        title: String,
        isExpanded: Binding<Bool>,
        action: Action? = nil,
        section: SidebarSection? = nil,
        hiddenSections: [SidebarSection] = [],
        onHideSection: (() -> Void)? = nil,
        onShowSection: ((SidebarSection) -> Void)? = nil,
        onShowAllSections: (() -> Void)? = nil,
        onOpenSidebarSettings: (() -> Void)? = nil
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.action = action
        self.section = section
        self.hiddenSections = hiddenSections
        self.onHideSection = onHideSection
        self.onShowSection = onShowSection
        self.onShowAllSections = onShowAllSections
        self.onOpenSidebarSettings = onOpenSidebarSettings
    }

    var body: some View {
        let header = HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { self.isExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(self.title)
                    Image(systemName: self.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .help(self.isExpanded ? L10n.string("Collapse \(self.title)") : L10n.string("Expand \(self.title)"))
            .accessibilityLabel(self.isExpanded ? L10n.string("Collapse \(self.title)") : L10n.string("Expand \(self.title)"))
            .accessibilityValue(self.isExpanded ? L10n.string("Expanded") : L10n.string("Collapsed"))

            Spacer()

            if let action {
                Button { action.perform() } label: {
                    Image(systemName: "plus")
                        .font(Typography.footnote)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(action.title)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier(action.identifier ?? "")
            }
        }
        .contentShape(Rectangle())
        .sidebarHeaderAccessibility(title: self.title, isExpanded: self.isExpanded) {
            withAnimation(.easeInOut(duration: 0.2)) { self.isExpanded.toggle() }
        }

        // Only attach the context menu when there's an action or visibility menu,
        // so bare headers don't get an empty right-click menu.
        if let action {
            header
                .accessibilityAction(named: action.title) { action.perform() }
                .contextMenu {
                    Button(L10n.string("\(action.title)\u{2026}")) { action.perform() }
                    if let section, let onHideSection {
                        Divider()
                        self.visibilityMenu(for: section, onHide: onHideSection)
                    }
                }
        } else if let section, let onHideSection {
            header
                .contextMenu {
                    self.visibilityMenu(for: section, onHide: onHideSection)
                }
        } else {
            header
        }
    }

    private func visibilityMenu(for section: SidebarSection, onHide: @escaping () -> Void) -> some View {
        SidebarSectionVisibilityMenu(
            section: section,
            hiddenSections: self.hiddenSections,
            onHide: onHide,
            onShow: { self.onShowSection?($0) },
            onShowAll: { self.onShowAllSections?() },
            onCustomize: self.onOpenSidebarSettings
        )
    }
}
