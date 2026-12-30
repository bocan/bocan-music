import SwiftUI

// MARK: - SidebarSection

/// Top-level sections rendered in the main navigation sidebar, in display order.
public enum SidebarSection: String, CaseIterable, Identifiable, Sendable {
    case localLibrary
    case sources
    case recents
    case queue
    case playlists

    /// Stable identifier matching the raw case name.
    public var id: String {
        self.rawValue
    }

    /// `UserDefaults` key storing whether this section is shown in the sidebar.
    public var storageKey: String {
        "ui.sidebar.show.\(self.rawValue)"
    }

    /// Localized display name matching the sidebar section header.
    public var title: String {
        switch self {
        case .localLibrary:
            L10n.string("Local Library")

        case .sources:
            L10n.string("Sources")

        case .recents:
            L10n.string("Recents")

        case .queue:
            L10n.string("Queue")

        case .playlists:
            L10n.string("Playlists")
        }
    }

    /// Localized tooltip explaining what toggling this section affects.
    public var toggleHelp: String {
        switch self {
        case .localLibrary:
            L10n.string(
                "Show or hide the Local Library section (Songs, Albums, Artists, Genres, Composers, Podcasts, and Radio) in the sidebar."
            )

        case .sources:
            L10n.string("Show or hide the Sources section (Subsonic and Jellyfin servers) in the sidebar.")

        case .recents:
            L10n.string(
                "Show or hide the Recents section (Recently Added, Recently Played, Most Played, and History) in the sidebar."
            )

        case .queue:
            L10n.string("Show or hide the Queue section (Up Next) in the sidebar.")

        case .playlists:
            L10n.string("Show or hide the Playlists section in the sidebar.")
        }
    }

    /// Accessibility identifier for the section's Settings toggle.
    public var settingsIdentifier: String {
        switch self {
        case .localLibrary:
            A11y.SidebarSections.showLocalLibrary

        case .sources:
            A11y.SidebarSections.showSources

        case .recents:
            A11y.SidebarSections.showRecents

        case .queue:
            A11y.SidebarSections.showQueue

        case .playlists:
            A11y.SidebarSections.showPlaylists
        }
    }
}

// MARK: - SidebarSectionVisibilityStorage

/// Persists per-section sidebar visibility as primitive `Bool` `@AppStorage` keys.
public struct SidebarSectionVisibilityStorage: DynamicProperty {
    /// Whether the Local Library section is shown in the sidebar.
    @AppStorage("ui.sidebar.show.localLibrary") public var localLibrary = true
    /// Whether the Sources section is shown in the sidebar.
    @AppStorage("ui.sidebar.show.sources") public var sources = true
    /// Whether the Recents section is shown in the sidebar.
    @AppStorage("ui.sidebar.show.recents") public var recents = true
    /// Whether the Queue section is shown in the sidebar.
    @AppStorage("ui.sidebar.show.queue") public var queue = true
    /// Whether the Playlists section is shown in the sidebar.
    @AppStorage("ui.sidebar.show.playlists") public var playlists = true

    /// Creates a visibility storage handle backed by `UserDefaults`.
    public init() {}

    /// Returns whether `section` is currently visible in the sidebar.
    public func isVisible(_ section: SidebarSection) -> Bool {
        switch section {
        case .localLibrary:
            self.localLibrary

        case .sources:
            self.sources

        case .recents:
            self.recents

        case .queue:
            self.queue

        case .playlists:
            self.playlists
        }
    }

    /// Sections that are currently hidden, in sidebar display order.
    public var hiddenSections: [SidebarSection] {
        SidebarSection.allCases.filter { !self.isVisible($0) }
    }

    /// `true` when every top-level sidebar section has been hidden.
    public var allHidden: Bool {
        self.allHidden(queueInSidePane: false)
    }

    /// `true` when every top-level sidebar section is hidden, counting a Queue
    /// section that has moved to the side pane as hidden from the sidebar too.
    public func allHidden(queueInSidePane: Bool) -> Bool {
        SidebarSection.allCases.allSatisfy { section in
            if section == .queue, queueInSidePane { return true }
            return !self.isVisible(section)
        }
    }

    /// Shows or hides `section`.
    public func setVisible(_ visible: Bool, for section: SidebarSection) {
        switch section {
        case .localLibrary:
            self.localLibrary = visible

        case .sources:
            self.sources = visible

        case .recents:
            self.recents = visible

        case .queue:
            self.queue = visible

        case .playlists:
            self.playlists = visible
        }
    }

    /// Restores every top-level sidebar section to visible.
    public func showAll() {
        self.localLibrary = true
        self.sources = true
        self.recents = true
        self.queue = true
        self.playlists = true
    }
}

// MARK: - SidebarSectionVisibilityMenu

/// Shared context-menu items appended to sidebar section headers so any section
/// can be hidden or restored right from the sidebar.
struct SidebarSectionVisibilityMenu: View {
    let section: SidebarSection
    let hiddenSections: [SidebarSection]
    let onHide: () -> Void
    let onShow: (SidebarSection) -> Void
    let onShowAll: () -> Void
    var onCustomize: (() -> Void)?

    var body: some View {
        Button(L10n.string("Hide \(self.section.title)")) {
            self.onHide()
        }
        if !self.hiddenSections.isEmpty {
            Menu(L10n.string("Hidden Sections")) {
                ForEach(self.hiddenSections) { hidden in
                    Button(L10n.string("Show \(hidden.title)")) {
                        self.onShow(hidden)
                    }
                }
                Divider()
                Button(L10n.string("Show All Sections")) {
                    self.onShowAll()
                }
            }
        }
        if let onCustomize {
            Button(L10n.string("Sidebar Settings\u{2026}")) {
                onCustomize()
            }
        }
    }
}
