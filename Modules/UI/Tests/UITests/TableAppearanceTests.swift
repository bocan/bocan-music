import AppKit
import Foundation
import SwiftUI
import Testing
@testable import UI

// MARK: - TableAppearanceTests

@MainActor
@Suite("Table appearance and Liquid Glass consistency")
struct TableAppearanceTests {
    private var uiSourcesURL: URL {
        // #filePath: .../Modules/UI/Tests/UITests/TableAppearanceTests.swift
        URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent("Sources/UI")
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: self.uiSourcesURL.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("TableAppearance.configure sets transparent inset table and custom header view")
    func configureSetsTransparentInsetTable() {
        let scrollView = NSScrollView()
        let tableView = NSTableView()
        scrollView.documentView = tableView

        TableAppearance.configure(scrollView: scrollView, tableView: tableView)

        #expect(scrollView.drawsBackground == false)
        #expect(scrollView.backgroundColor == .clear)
        #expect(scrollView.contentView.drawsBackground == false)
        #expect(tableView.backgroundColor == .clear)
        #expect(tableView.style == .inset)
        #expect(tableView.usesAlternatingRowBackgroundColors == false)
        #expect(tableView.gridStyleMask.isEmpty)
        #expect(tableView.headerView is GlassTableHeaderView)
        let backdrop = tableView.headerView?.subviews.compactMap { $0 as? NSVisualEffectView }.first
        #expect(backdrop?.material == .windowBackground)
        #expect(backdrop?.blendingMode == .withinWindow)
    }

    @Test("TableAppearance.configure keeps the header context menu when replacing the header view")
    func configurePreservesHeaderMenu() {
        let scrollView = NSScrollView()
        let tableView = NSTableView()
        scrollView.documentView = tableView
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Title", action: nil, keyEquivalent: ""))
        tableView.headerView?.menu = menu

        TableAppearance.configure(scrollView: scrollView, tableView: tableView)

        #expect(tableView.headerView is GlassTableHeaderView)
        #expect(tableView.headerView?.menu === menu)
    }

    @Test("TableAppearance.rowHeight returns expected heights for each density")
    func rowHeightByDensity() {
        #expect(TableAppearance.rowHeight(for: "compact") == 24)
        #expect(TableAppearance.rowHeight(for: nil) == 32)
        #expect(TableAppearance.rowHeight(for: "normal") == 32)
        #expect(TableAppearance.rowHeight(for: "spacious") == 40)
    }

    @Test("TrackTable.displayYear strips ISO date tails and preserves plain text")
    func displayYearFormatting() {
        #expect(TrackTable.displayYear(yearText: "2024-06-14", year: 2024) == "2024")
        #expect(TrackTable.displayYear(yearText: "1980-08", year: 1980) == "1980")
        #expect(TrackTable.displayYear(yearText: "1999/03/01", year: 1999) == "1999")
        #expect(TrackTable.displayYear(yearText: "1999", year: 1999) == "1999")
        #expect(TrackTable.displayYear(yearText: "c. 1970", year: 1970) == "c. 1970")
        #expect(TrackTable.displayYear(yearText: "", year: 1975) == "1975")
        #expect(TrackTable.displayYear(yearText: "", year: 0).isEmpty)
    }

    @Test("CoverArtTableCell uses continuous 5 pt rounded corners")
    func coverArtCellRoundedCorners() {
        let cell = CoverArtTableCell(identifier: NSUserInterfaceItemIdentifier("test.art"))
        let container = cell.subviews.first
        #expect(container?.layer?.cornerRadius == 5)
        #expect(container?.layer?.cornerCurve == .continuous)
    }

    @Test("TableAppearance.styleTextCell applies role colours and alignment")
    func styleTextCellRoles() throws {
        let baseFont = NSFont.preferredFont(forTextStyle: .body)
        let cell = TableCells.text(NSUserInterfaceItemIdentifier("test.style"), in: NSTableView())
        let field = try #require(cell.textField)

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .primary, alignment: .left, isNowPlaying: false)
        #expect(field.textColor == .labelColor)
        #expect(field.alignment == .left)

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .primary, alignment: .left, isNowPlaying: true)
        #expect(field.textColor == .controlAccentColor)

        cell.backgroundStyle = .emphasized
        #expect(field.textColor == .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        #expect(field.textColor == .controlAccentColor)

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .secondary, alignment: .left, isNowPlaying: false)
        #expect(field.textColor == .secondaryLabelColor)

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .numeric, alignment: .right, isNowPlaying: false)
        #expect(field.textColor == .secondaryLabelColor)
        #expect(field.alignment == .right)

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .rating, alignment: .left, isNowPlaying: false)
        #expect(field.textColor == NSColor(Color.ratingFill))

        TableAppearance.styleTextCell(cell, baseFont: baseFont, role: .muted, alignment: .left, isNowPlaying: false)
        #expect(field.textColor == .tertiaryLabelColor)
    }

    @Test("the now-playing title switches to selected text colour on an emphasized row")
    func nowPlayingTitleOnSelectedRow() throws {
        let cell = TableCells.text(NSUserInterfaceItemIdentifier("test.selected"), in: NSTableView())
        let field = try #require(cell.textField)

        TableAppearance.styleTextCell(
            cell,
            baseFont: NSFont.preferredFont(forTextStyle: .body),
            role: .primary,
            isNowPlaying: true
        )
        cell.backgroundStyle = .emphasized
        #expect(field.textColor == .alternateSelectedControlTextColor)

        cell.backgroundStyle = .normal
        #expect(field.textColor == .controlAccentColor)
    }

    @Test("All four song tables configure TableAppearance and install a diffable row view provider")
    func allFourTablesUseTableAppearance() throws {
        let tables = [
            "Browse/TrackTable.swift",
            "Browse/Subsonic/SubsonicSongTable.swift",
            "Browse/Jellyfin/JellyfinSongTable.swift",
            "History/HistoryTable.swift",
        ]
        for path in tables {
            let text = try self.source(path)
            #expect(text.contains("TableAppearance.configure("), "\(path) must configure TableAppearance")
            #expect(text.contains("TableAppearance.applyHeaderCells("), "\(path) must apply GlassTableHeaderCell")
            #expect(text.contains("rowViewProvider ="), "\(path) must install GlassTableRowView via rowViewProvider")
            #expect(text.contains("TableAppearance.makeRowView("), "\(path) must build GlassTableRowView")
        }
    }

    @Test("TableAppearance.makeRowView returns a configured reusable GlassTableRowView")
    func makeRowViewReturnsGlassRowView() {
        let tableView = NSTableView()
        let row = TableAppearance.makeRowView(in: tableView, row: 1, isNowPlaying: true)
        #expect(row.identifier == TableAppearance.rowViewIdentifier)
        #expect(row.isAlternateRow)
        #expect(row.isNowPlaying)
    }

    @Test("Liquid Glass surface modifier gates glassEffect on macOS 26 and respects Reduce Transparency")
    func liquidGlassModifierGuards() throws {
        let text = try self.source("Theme/HighContrastModifier.swift")
        #expect(text.contains("#available(macOS 26.0, *)"))
        #expect(text.contains(".glassEffect(.regular, in: self.shape)"))
        #expect(text.contains("accessibilityReduceTransparency"))
        #expect(text.contains("bocanReduceTransparency"))
    }

    @Test("RootView hosts TrailingSidePane in the outer HStack and attaches the floating strip inset")
    func rootViewBottomInsetAndTrailingPane() throws {
        let text = try self.source("AppRoot/RootView.swift")
        let hstack = try #require(text.range(of: "HStack(spacing: 0)"))
        let afterHStack = text[hstack.lowerBound...]
        let trailing = try #require(afterHStack.range(of: "TrailingSidePane("))
        let bottomInset = try #require(afterHStack.range(of: ".safeAreaInset(edge: .bottom"))
        #expect(bottomInset.lowerBound > trailing.lowerBound)
        #expect(afterHStack.contains("queuePaneVisible: self.$queuePaneVisible"))
        #expect(afterHStack.contains("visualizerPaneVisible: self.$visualizerPaneVisible"))
        #expect(afterHStack.contains("Sidebar(vm: self.vm, bottomClearance:"))
    }

    @Test("MainToolbarItems binds pane visibility dynamically and enforces mutual exclusivity")
    func mainToolbarBindingsAndExclusivity() throws {
        let text = try self.source("AppRoot/MainToolbarItems.swift")
        #expect(text.contains("@Binding var lyricsPaneVisible: Bool"))
        #expect(text.contains("@Binding var visualizerPaneVisible: Bool"))
        #expect(text.contains("toggleTrailingPane("))
    }

    @Test("LyricsPane and VisualizerPane use floating Liquid Glass chrome")
    func trailingPanesUseGlassChrome() throws {
        let lyrics = try self.source("Lyrics/LyricsPane.swift")
        #expect(lyrics.contains(".liquidGlassInspectorPanel(cornerRadius: 16)"))
        #expect(lyrics.contains("GlassPaneResizeHandle(paneWidth: self.$paneWidth)"))
        #expect(lyrics.contains(".padding(.leading, 8)"))

        let visualizer = try self.source("Visualizers/VisualizerPane.swift")
        #expect(visualizer.contains(".background(Color.black, ignoresSafeAreaEdges: [])"))
        #expect(!visualizer.contains(".background(Color.black)"))
        #expect(visualizer.contains("GlassPaneResizeHandle(paneWidth: self.$paneWidth, onDarkCanvas: true)"))
        #expect(visualizer.contains(".padding(.leading, 8)"))
    }

    @Test("Mini Player and Menu Bar popup use Liquid Glass surfaces")
    func miniPlayerAndMenuBarUseLiquidGlass() throws {
        let miniView = try self.source("MiniPlayer/MiniPlayerView.swift")
        #expect(miniView.contains(".liquidGlassCapsule()"))
        #expect(!miniView.contains("Color.white.opacity"))

        let miniSquare = try self.source("MiniPlayer/MiniPlayerSquare.swift")
        #expect(miniSquare.contains(".liquidGlassCard(cornerRadius: 14)"))
        #expect(miniSquare.contains("Color.clear"))
        #expect(miniSquare.contains(".clipped()"))

        let miniVisualizer = try self.source("MiniPlayer/MiniPlayerVisualizer.swift")
        #expect(miniVisualizer.contains(".liquidGlassCard(cornerRadius: 14)"))

        let tracker = try self.source("Utility/MainWindowTracker.swift")
        #expect(tracker.contains("titlebarAppearsTransparent = true"))
        #expect(tracker.contains("isMovableByWindowBackground = true"))

        let menuBar = try self.source("MenuBarExtra/MenuBarExtraScene.swift")
        #expect(menuBar.contains("GlassPaneIconButtonStyle("))
        #expect(menuBar.contains("help: L10n.string(\"Drag to move through the track.\")"))
    }

    @Test("Detail headers, browse lists, HUDs, and banners adopt Liquid Glass surfaces")
    func detailHeadersListsAndBannersUseLiquidGlass() throws {
        for path in [
            "Browse/AlbumDetailView.swift",
            "Browse/ArtistsView.swift",
            "Playlists/PlaylistHeader.swift",
            "Playlists/Smart/SmartPlaylistDetailView.swift",
            "Browse/Subsonic/SubsonicAlbumDetailView.swift",
            "Browse/Subsonic/SubsonicArtistDetailView.swift",
            "Browse/Jellyfin/JellyfinAlbumDetailView.swift",
            "Browse/Jellyfin/JellyfinArtistDetailView.swift",
        ] {
            let text = try self.source(path)
            #expect(text.contains(".liquidGlassHeaderBackground()"), "\(path) must use liquidGlassHeaderBackground()")
        }

        for path in [
            "Browse/ArtistsView.swift",
            "Browse/GenresView.swift",
            "Browse/ComposersView.swift",
            "Browse/Radio/RadioView.swift",
        ] {
            let text = try self.source(path)
            #expect(text.contains(".scrollContentBackground(.hidden)"), "\(path) must hide opaque list background")
        }

        for path in [
            "Visualizers/NowPlayingOverlay.swift",
            "Visualizers/VisualizerControlOverlay.swift",
            "AppRoot/CrashRecoveryBanner.swift",
            "AppRoot/DiagnosticsConsentBanner.swift",
            "Browse/Subsonic/SubsonicOfflineBanner.swift",
            "Browse/Jellyfin/JellyfinBrowseSupport.swift",
        ] {
            let text = try self.source(path)
            #expect(text.contains(".liquidGlassCard("), "\(path) must use liquidGlassCard")
        }
    }

    @Test("Sync offset icon delegates tinting to GlassPaneIconButtonStyle and Settings uses unified Liquid Glass chrome")
    func syncOffsetIconAndSettingsChrome() throws {
        let offset = try self.source("Lyrics/LyricsOffsetControl.swift")
        #expect(!offset.contains("AnyShapeStyle(.primary)"))

        let settings = try self.source("Settings/SettingsScene.swift")
        #expect(settings.contains(".scrollContentBackground(.hidden)"))
        #expect(settings.contains("window.toolbarStyle = .unified"))
    }

    @Test("Sidebar and song tables reserve bottom clearance above the floating playback bar")
    func floatingBarScrollClearance() throws {
        let sidebar = try self.source("AppRoot/Sidebar.swift")
        #expect(sidebar.contains("public var bottomClearance: CGFloat"))

        let root = try self.source("AppRoot/RootView.swift")
        #expect(root.contains("bottomClearance: Theme.nowPlayingStripHeight + 18"))
        #expect(root.contains(".contentMargins(.bottom, Theme.nowPlayingStripHeight + 18, for: .scrollContent)"))

        let scrollView = GlassTableScrollView()
        #expect(scrollView.minimumBottomInset >= Theme.nowPlayingStripHeight)
    }
}
