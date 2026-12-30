import Foundation

/// Accessibility identifiers for hiding and showing top-level sidebar sections.
public extension A11y {
    /// Identifiers for the sidebar-section visibility toggles and recovery button.
    enum SidebarSections {
        /// Toggle for the Local Library sidebar section in Settings.
        public static let showLocalLibrary = "settings.appearance.sidebar.localLibrary"
        /// Toggle for the Sources sidebar section in Settings.
        public static let showSources = "settings.appearance.sidebar.sources"
        /// Toggle for the Recents sidebar section in Settings.
        public static let showRecents = "settings.appearance.sidebar.recents"
        /// Toggle for the Queue sidebar section in Settings.
        public static let showQueue = "settings.appearance.sidebar.queue"
        /// Toggle for the Playlists sidebar section in Settings.
        public static let showPlaylists = "settings.appearance.sidebar.playlists"
        /// Recovery button shown in the sidebar when every section is hidden.
        public static let showAllButton = "sidebar.showAllSections"
    }
}
