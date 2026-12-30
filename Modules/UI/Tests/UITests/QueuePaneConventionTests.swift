import Foundation
import Testing
@testable import UI

// MARK: - QueuePaneConventionTests

@Suite("Up Next side pane")
struct QueuePaneConventionTests {
    private var uiRootURL: URL {
        // #filePath: .../Modules/UI/Tests/UITests/QueuePaneConventionTests.swift
        URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
    }

    private var repoRootURL: URL {
        self.uiRootURL
            .deletingLastPathComponent() // Modules/
            .deletingLastPathComponent() // repo root
    }

    private func uiSource(_ relativePath: String) throws -> String {
        try String(contentsOf: self.uiRootURL.appendingPathComponent("Sources/UI/\(relativePath)"), encoding: .utf8)
    }

    private func repoSource(_ relativePath: String) throws -> String {
        try String(contentsOf: self.repoRootURL.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func catalog() throws -> [String: Any] {
        let url = self.uiRootURL.appendingPathComponent("Sources/UI/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["strings"] as? [String: Any]) ?? [:]
    }

    @Test("QueuePane keys and accessibility identifiers stay stable")
    func keysAndIdentifiers() {
        #expect(QueuePane.visibleKey == "queue.paneVisible")
        #expect(QueuePane.showInSidePaneKey == "queue.showInSidePane")
        #expect(QueuePane.widthKey == "queue.paneWidth")
        #expect(A11y.QueuePane.pane == "queuePane")
        #expect(A11y.QueuePane.closeButton == "queuePane.close")
        #expect(A11y.QueuePane.clearButton == "queuePane.clear")
        #expect(A11y.QueuePane.toolbarToggle == "toolbar.queue")
        #expect(A11y.QueuePane.showInSidePaneToggle == "settings.appearance.queueInSidePane")
    }

    @Test("Toolbar adds Up Next toggle next to Lyrics and Visualizer with mutual exclusivity")
    func toolbarWiring() throws {
        let toolbar = try self.uiSource("AppRoot/MainToolbarItems.swift")
        #expect(toolbar.contains("A11y.QueuePane.toolbarToggle"))
        #expect(toolbar.contains("toggleTrailingPane("))
        #expect(toolbar.contains("self.queuePaneVisible"))

        let root = try self.uiSource("AppRoot/RootView.swift")
        #expect(root.contains("queuePaneVisible: self.$queuePaneVisible"))
        #expect(root.contains("TrailingSidePane("))
    }

    @Test("Sidebar, Appearance settings, QueueView, and commands honor the side pane setting")
    func sidePaneSettingWiring() throws {
        let sidebar = try self.uiSource("AppRoot/Sidebar.swift")
        #expect(sidebar.contains("if !self.showQueueInSidePane"))

        let settings = try self.uiSource("Settings/AppearanceSettingsView.swift")
        #expect(settings.contains("A11y.QueuePane.showInSidePaneToggle"))
        #expect(settings.contains("Show Up Next in side pane"))

        let queue = try self.uiSource("Browse/QueueView.swift")
        #expect(queue.contains("public var setsNavigationTitle: Bool"))
        #expect(queue.contains("OptionalNavigationTitle"))

        let commands = try self.repoSource("App/BocanCommands.swift")
        #expect(commands.contains("QueuePane.showInSidePaneKey"))
        #expect(commands.contains("QueuePane.visibleKey"))

        let lyricsVM = try self.uiSource("Lyrics/LyricsViewModel.swift")
        #expect(lyricsVM.contains("!UserDefaults.standard.bool(forKey: QueuePane.visibleKey)"))
    }

    @Test("E2E toolbar crawl and completeness registry include toolbar.queue")
    func e2eToolbarRegistry() throws {
        let surface = try self.repoSource("UITests/Surfaces/ToolbarSurfaceTests.swift")
        #expect(surface.contains("\"toolbar.queue\""))
        let completeness = try self.repoSource("UITests/Surfaces/SurfaceCompletenessTests.swift")
        #expect(completeness.contains("\"toolbar.queue\""))
    }

    @Test("Catalog includes en-XA entries for all new Up Next side pane keys")
    func catalogEntriesExist() throws {
        let strings = try self.catalog()
        let requiredKeys = [
            "Hide Up Next",
            "Show Up Next",
            "Toggle Up Next side pane (⌥⌘U)",
            "Up Next pane",
            "Close Up Next pane",
            "Clear queue",
            "Clear all tracks from the queue (⌘⇧⌫)",
            "%@ remaining",
            "Show Up Next in side pane",
            "Moves Up Next out of the sidebar and opens it in the right-hand side pane alongside your library.",
            "Right-click tracks and choose Add to Queue, or drag them onto the Up Next sidebar section. "
                + "Open the queue in the right-hand side pane from the toolbar button, view it under "
                + "Playback → Show Up Next (⌘⌥U), or move Up Next out of the sidebar under Bòcan → Settings… → Appearance.",
        ]
        for key in requiredKeys {
            let locs = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            #expect(locs?["en-XA"] != nil, "missing en-XA localization for \(key)")
        }
    }
}
