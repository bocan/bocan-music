import Foundation

/// Accessibility identifiers for the Up Next trailing side pane and its controls.
public extension A11y {
    /// Identifiers for the Up Next side pane, toolbar toggle, and Settings option.
    enum QueuePane {
        /// The Up Next trailing side pane container.
        public static let pane = "queuePane"
        /// The close button in the Up Next side pane header.
        public static let closeButton = "queuePane.close"
        /// The clear-queue button in the Up Next side pane header.
        public static let clearButton = "queuePane.clear"
        /// The main-window toolbar button that toggles the Up Next side pane.
        public static let toolbarToggle = "toolbar.queue"
        /// The Appearance settings toggle that moves Up Next into the side pane.
        public static let showInSidePaneToggle = "settings.appearance.queueInSidePane"
    }
}
