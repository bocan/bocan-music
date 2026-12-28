import Foundation
import Testing
@testable import UI

// MARK: - SidebarSectionVisibilityTests

@Suite("Sidebar section visibility")
struct SidebarSectionVisibilityTests {
    private var uiSourcesURL: URL {
        // #filePath: .../Modules/UI/Tests/UITests/SidebarSectionVisibilityTests.swift
        URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent("Sources/UI")
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: self.uiSourcesURL.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func catalog() throws -> [String: Any] {
        let url = self.uiSourcesURL.appendingPathComponent("Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["strings"] as? [String: Any]) ?? [:]
    }

    @Test("All sections follow sidebar display order with unique keys and identifiers")
    func metadataIsCompleteAndUnique() {
        let sections = SidebarSection.allCases
        #expect(sections == [.localLibrary, .sources, .recents, .queue, .playlists])

        let keys = sections.map(\.storageKey)
        #expect(Set(keys).count == sections.count)
        #expect(keys.allSatisfy { $0.hasPrefix("ui.sidebar.show.") })

        let identifiers = sections.map(\.settingsIdentifier)
        #expect(Set(identifiers).count == sections.count)
        #expect(identifiers == [
            A11y.SidebarSections.showLocalLibrary,
            A11y.SidebarSections.showSources,
            A11y.SidebarSections.showRecents,
            A11y.SidebarSections.showQueue,
            A11y.SidebarSections.showPlaylists,
        ])

        for section in sections {
            #expect(!section.title.isEmpty)
            #expect(!section.toggleHelp.isEmpty)
        }
    }

    @Test("Sidebar gates all five sections and offers empty-sidebar recovery")
    func sidebarWiring() throws {
        let sidebar = try self.source("AppRoot/Sidebar.swift")
        for flag in ["localLibrary", "sources", "recents", "queue", "playlists"] {
            #expect(sidebar.contains("if self.sectionVisibility.\(flag)"), "missing visibility gate for \(flag)")
        }
        #expect(sidebar.contains("if self.sectionVisibility.allHidden"))
        #expect(sidebar.contains("A11y.SidebarSections.showAllButton"))
        #expect(sidebar.contains(".playlistSidebarPresentations("))
    }

    @Test("Appearance settings exposes all five section toggles with help and identifiers")
    func appearanceSettingsWiring() throws {
        let settings = try self.source("Settings/AppearanceSettingsView.swift")
        for caseName in ["localLibrary", "sources", "recents", "queue", "playlists"] {
            #expect(settings.contains("isOn: self.sidebarVisibility.$\(caseName)"), "missing toggle for \(caseName)")
            #expect(settings.contains("SidebarSection.\(caseName).toggleHelp"), "missing help for \(caseName)")
            #expect(
                settings.contains("SidebarSection.\(caseName).settingsIdentifier"),
                "missing accessibility identifier for \(caseName)"
            )
        }
    }

    @Test("Section headers wire the shared visibility context menu")
    func headerMenusWiring() throws {
        let sources = try self.source("AppRoot/SubsonicSidebarSection.swift")
        #expect(sources.contains("SidebarSectionVisibilityMenu("))
        let playlists = try self.source("Playlists/PlaylistSidebarSection.swift")
        #expect(playlists.contains("SidebarSectionVisibilityMenu("))
    }

    @Test("Catalog includes en-XA entries for all new sidebar visibility keys")
    func catalogEntriesExist() throws {
        let strings = try self.catalog()
        let requiredKeys = [
            "Sidebar Sections",
            "Hide %@",
            "Show %@",
            "Hidden Sections",
            "Show All Sections",
            "Sidebar Settings\u{2026}",
            "All sidebar sections are hidden.",
            "Restore every hidden section to the sidebar.",
            "Show or hide the Local Library section (Songs, Albums, Artists, Genres, Composers, Podcasts, and Radio) in the sidebar.",
            "Show or hide the Sources section (Subsonic and Jellyfin servers) in the sidebar.",
            "Show or hide the Recents section (Recently Added, Recently Played, Most Played, and History) in the sidebar.",
            "Show or hide the Queue section (Up Next) in the sidebar.",
            "Show or hide the Playlists section in the sidebar.",
            "Hiding sidebar sections",
            "Right-click any sidebar section header to hide it or bring hidden sections back, "
                + "or toggle each section under Bòcan → Settings… → Appearance.",
        ]
        for key in requiredKeys {
            let locs = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            #expect(locs?["en-XA"] != nil, "missing en-XA localization for \(key)")
        }
    }
}
