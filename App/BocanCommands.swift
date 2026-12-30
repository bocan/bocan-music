import Library
import SwiftUI
import UI

// MARK: - BocanCommands

/// Application menu commands. VMs are plain `let` (not `@ObservedObject`/`@Bindable`) to
/// prevent menu-bar rebuilds on every playback tick or 60 fps visualizer update, which
/// starves the audio buffer. Live-state labels read `@AppStorage` keys directly.
struct BocanCommands: Commands {
    let vm: LibraryViewModel
    let windowMode: WindowModeController
    let lyricsVM: LyricsViewModel
    let visualizerVM: VisualizerViewModel
    let settingsRouter: SettingsRouter
    let updateController: UpdateController
    /// Mirrors `LyricsViewModel.paneVisible` (`@AppStorage("lyrics.paneVisible")`).
    @AppStorage("lyrics.paneVisible") private var lyricsPaneVisible = false
    /// Mirrors `QueuePane` visible state for the Playback menu's Show/Hide Up Next label.
    @AppStorage(QueuePane.visibleKey) private var queuePaneVisible = false
    /// Mirrors the Settings preference: when on, `Show Up Next` toggles the side pane.
    @AppStorage(QueuePane.showInSidePaneKey) private var showQueueInSidePane = false
    /// Mirrors `LyricsViewModel.lrclibEnabled` (`@AppStorage("lyrics.lrclibEnabled")`).
    /// Not `private`: the Track menu lives in an extension file.
    @AppStorage("lyrics.lrclibEnabled") var lyricsLrclibEnabled = false
    /// Mirrors `VisualizerViewModel.paneVisible` (`@AppStorage("visualizer.paneVisible")`).
    @AppStorage("visualizer.paneVisible") private var visualizerPaneVisible = false
    /// Mirrors `NowPlayingStrip.showRecentScrobbles` (`@AppStorage("scrobble.showRecentSheet")`).
    @AppStorage("scrobble.showRecentSheet") private var showRecentScrobbles = false
    /// Mirrors whether the Immersive Mode window is open (`ImmersiveWindowView`
    /// keeps `ui.immersive.visible` current, ADR-089).
    @AppStorage("ui.immersive.visible") private var immersiveOpen = false
    /// Mirrors `LibraryViewModel.isScanning`. CommandGroup items on system
    /// menus only re-evaluate `.disabled` when this body rebuilds, so
    /// enablement must come from defaults, not the plain-`let` VM.
    @AppStorage("library.scanActive") private var libraryScanActive = false
    /// Mirrors "the active destination is a collection listing"
    /// (`LibraryViewModel.selectedDestination` didSet), same rebuild rule.
    @AppStorage("library.collectionListingActive") private var collectionListingActive = false
    /// Mirrors `LibraryViewModel.selectedDestination` being an artist page
    /// (its didSet), so Track > Get Info stays live for the artist sheet (#413).
    @AppStorage("library.artistPageActive") var artistPageActive = false
    /// In-app Reduce Motion toggle, mirrored so menu-driven pane changes can match
    /// the toolbar buttons' animation behaviour (issue #312).
    @AppStorage("appearance.reduceMotion") private var appReduceMotion = false
    // Collection listing view modes, mirrored so the "View as" menu can read and
    // write the same keys the Artists/Genres/Composers views observe (phase
    // 23-3). Not `private`: the routing helpers live in an extension file.
    @CollectionViewModeStorage("artists.viewMode") var artistsViewMode
    @CollectionViewModeStorage("genres.viewMode") var genresViewMode
    @CollectionViewModeStorage("composers.viewMode") var composersViewMode
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    // Internal (not private): the file-split command extensions
    // (`BocanCommands+Tools.swift`) open windows too.
    @Environment(\.openWindow) var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    /// `true` when motion should be suppressed (system Reduce Motion or the in-app toggle).
    private var reduceMotion: Bool {
        self.systemReduceMotion || self.appReduceMotion
    }

    /// Toggles `flag`, animating the change the same way the lyrics/visualizer
    /// toolbar buttons do, unless Reduce Motion is active (issue #312).
    private func toggleAnimated(_ flag: Binding<Bool>) {
        if self.reduceMotion {
            flag.wrappedValue.toggle()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                flag.wrappedValue.toggle()
            }
        }
    }

    /// Toggles the Up Next side pane with the same animation as the other pane
    /// toggles, closing Lyrics and the Visualizer first so the trailing slot
    /// keeps one pane, unless Reduce Motion is active.
    private func toggleQueuePane() {
        let apply = {
            let opening = !self.queuePaneVisible
            if opening {
                if self.lyricsPaneVisible {
                    self.lyricsPaneVisible = false
                }
                if self.visualizerPaneVisible {
                    self.visualizerPaneVisible = false
                }
            }
            self.queuePaneVisible = opening
        }
        if self.reduceMotion {
            apply()
        } else {
            withAnimation(.easeInOut(duration: 0.2), apply)
        }
    }

    var body: some Commands {
        // Custom About window (credits + Check for Updates), with Check for
        // Updates kept in the app menu per macOS convention.
        CommandGroup(replacing: .appInfo) {
            Button("About Bòcan") {
                self.openWindow(id: "about")
            }

            Button("Check for Updates\u{2026}") {
                self.updateController.checkForUpdates()
            }
            .disabled(!self.updateController.canCheckForUpdates)
            .help("Check whether a newer version of Bòcan is available.")
        }

        CommandGroup(replacing: .newItem) {
            Button("New Playlist…") {
                self.vm.playlistSidebar.beginNewPlaylist()
            }
            .keyboardShortcut(KeyBindings.newPlaylist)

            Button("New Smart Playlist…") {
                self.vm.playlistSidebar.beginNewSmartPlaylist()
            }
            .keyboardShortcut(KeyBindings.newSmartPlaylist)

            Button("New Playlist Folder…") {
                self.vm.playlistSidebar.beginNewFolder()
            }

            Divider()

            Button("Add Folder to Library…") {
                Task { await self.vm.addFolderByPicker() }
            }
            .keyboardShortcut(KeyBindings.addFolder)

            Button("Add Files to Library…") {
                Task { await self.vm.addFilesByPicker() }
            }
            .keyboardShortcut(KeyBindings.addFiles)

            // Deep-link straight to Settings ▸ Sources so server setup is
            // discoverable from a menu, not only the sidebar (#305).
            Button("Music Sources…") {
                self.settingsRouter.open(.sources)
                self.openSettings()
            }
            .help("Add or manage streaming music servers (Subsonic and Jellyfin)")

            Divider()

            // Quick / Full rescan. ⌘R is Reveal in Finder and ⌘⇧R is Clear Sort,
            // so these use ⌥-modifiers.
            Button("Quick Rescan Library") {
                self.vm.rescanLibrary(mode: .quick)
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(self.libraryScanActive)

            Button("Full Rescan Library") {
                self.vm.rescanLibrary(mode: .full)
            }
            .keyboardShortcut("r", modifiers: [.command, .option, .shift])
            .disabled(self.libraryScanActive)

            Divider()

            // ⌘⇧O is Add Folder, so Import Playlist gets ⌘⌥⇧O.
            Button("Import Playlist…") {
                self.vm.isPlaylistImportSheetPresented = true
            }
            .keyboardShortcut("o", modifiers: [.command, .option, .shift])
        }

        // Restore the standard Show/Hide Sidebar item; the system also manages
        // Enter Full Screen here. Using the system View menu (not a custom
        // CommandMenu) guarantees a single View menu in the right place (#303/#304).
        SidebarCommands()

        // View menu: presentation toggles for the panes and auxiliary windows.
        // Per HIG these belong under View, not the Window menu (#303); appended
        // after the sidebar group so they sit below Show/Hide Sidebar.
        CommandGroup(after: .sidebar) {
            // ⌘L is reserved for "Love" (the Track menu); Show Lyrics uses ⌘⌥L.
            Button(self.lyricsPaneVisible ? "Hide Lyrics" : "Show Lyrics") {
                self.toggleAnimated(self.$lyricsPaneVisible)
            }
            .keyboardShortcut("l", modifiers: [.command, .option])

            Button(self.visualizerPaneVisible ? "Hide Visualizer" : "Show Visualizer") {
                self.toggleAnimated(self.$visualizerPaneVisible)
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])

            Button("Open Fullscreen Visualizer") {
                self.openWindow(id: "visualizer-fullscreen")
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Button("Toggle Miniplayer") {
                self.windowMode.toggleMiniPlayer()
            }
            .keyboardShortcut("m", modifiers: [.command, .option])

            // ⌘I is Get Info and ⌥⌘I is Identify Track; Immersive Mode takes ⇧⌘I.
            Button(self.immersiveOpen ? "Exit Immersive Mode" : "Enter Immersive Mode") {
                if self.immersiveOpen {
                    self.dismissWindow(id: "immersive")
                } else {
                    self.openWindow(id: "immersive")
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])

            Divider()

            Button("Show Recent Scrobbles") {
                self.showRecentScrobbles = true
            }
            .keyboardShortcut("s", modifiers: [.command, .option, .shift])
            .help("Show the list of recently scrobbled tracks and their submission status")

            Divider()

            Button("Equaliser & DSP…") {
                self.openWindow(id: "dsp")
            }
            .keyboardShortcut(KeyBindings.showEQPanel)

            Divider()

            // Mirrors the List / Grid toggle for the active collection listing
            // (Artists, Genres, Composers): a header row plus two checkmarked
            // toggle items. Not an inline Picker: a menu Picker's options
            // ignore `.disabled` entirely (they stay clickable and write the
            // mode while the header greys out), so each item is gated
            // individually instead (ADR-081 enablement matrix).
            Text("View as")
            Toggle("as List", isOn: self.viewModeIsOn(.list))
                .disabled(!self.collectionListingActive)
            Toggle("as Album Grid", isOn: self.viewModeIsOn(.grid))
                .disabled(!self.collectionListingActive)
        }

        CommandMenu("Playback") {
            Button("Play / Pause") {
                Task { await self.vm.nowPlaying.playPause() }
            }
            .keyboardShortcut(KeyBindings.playPause)

            Button("Next Track") {
                Task { await self.vm.nowPlaying.next() }
            }
            .keyboardShortcut(KeyBindings.nextTrack)
            .disabled(self.vm.nowPlaying.nowPlayingTrackID == nil)

            Button("Previous Track") {
                Task { await self.vm.nowPlaying.previous() }
            }
            .keyboardShortcut(KeyBindings.previousTrack)
            .disabled(self.vm.nowPlaying.nowPlayingTrackID == nil)

            Button("Restart Track") {
                Task { await self.vm.nowPlaying.restartTrack() }
            }
            .keyboardShortcut(KeyBindings.restartTrack)
            .disabled(self.vm.nowPlaying.nowPlayingTrackID == nil)

            Divider()

            Button(self.vm.nowPlaying.isMuted ? "Unmute" : "Mute") {
                Task { await self.vm.nowPlaying.toggleMute() }
            }
            .keyboardShortcut(KeyBindings.mute)

            Button("Increase Volume") {
                Task { await self.vm.nowPlaying.increaseVolume() }
            }
            .keyboardShortcut(KeyBindings.increaseVolume)

            Button("Decrease Volume") {
                Task { await self.vm.nowPlaying.decreaseVolume() }
            }
            .keyboardShortcut(KeyBindings.decreaseVolume)

            // Keyboard-accessible mode toggles.
            Button("Toggle Shuffle") {
                Task { await self.vm.nowPlaying.toggleShuffle() }
            }
            .keyboardShortcut(KeyBindings.toggleShuffle)

            Button("Cycle Repeat") {
                Task { await self.vm.nowPlaying.cycleRepeat() }
            }
            .keyboardShortcut(KeyBindings.cycleRepeat)

            Button("Toggle Stop After Current") {
                Task { await self.vm.nowPlaying.toggleStopAfterCurrent() }
            }
            .keyboardShortcut(KeyBindings.stopAfterCurrent)
            .disabled(self.vm.nowPlaying.nowPlayingTrackID == nil)

            Divider()

            // Gated on any current item, not just a library track: a
            // restored radio/stream queue must be clearable too (ADR-081).
            Button("Clear Queue") {
                Task { await self.vm.requestClearQueue() }
            }
            .keyboardShortcut(KeyBindings.clearQueue)
            .disabled(!self.vm.nowPlaying.hasCurrentItem)

            Button(self.showQueueInSidePane && self.queuePaneVisible ? "Hide Up Next" : "Show Up Next") {
                if self.showQueueInSidePane {
                    self.toggleQueuePane()
                } else {
                    Task { await self.vm.selectDestination(.upNext) }
                }
            }
            .keyboardShortcut(KeyBindings.showUpNext)

            Divider()

            Menu("Playback Speed") {
                ForEach(NowPlayingViewModel.quickRates, id: \.self) { rate in
                    Button(PlaybackRateLabel.string(for: rate)) {
                        Task { await self.vm.nowPlaying.setRate(rate) }
                    }
                }
            }

            Button("Increase Speed") {
                Task { await self.vm.nowPlaying.increaseSpeed() }
            }
            .keyboardShortcut(KeyBindings.increaseSpeed)

            Button("Decrease Speed") {
                Task { await self.vm.nowPlaying.decreaseSpeed() }
            }
            .keyboardShortcut(KeyBindings.decreaseSpeed)

            Button("Reset Speed to 1×") {
                Task { await self.vm.nowPlaying.resetSpeed() }
            }
            .keyboardShortcut(KeyBindings.resetSpeed)

            Divider()

            Menu("Sleep Timer") {
                Picker(
                    "Sleep Timer",
                    selection: Binding(
                        get: { self.vm.nowPlaying.sleepTimerActiveMinutes },
                        set: { minutes in
                            Task {
                                await self.vm.nowPlaying.setSleepTimer(
                                    minutes: minutes,
                                    fadeOut: self.vm.nowPlaying.sleepTimerFadeOut
                                )
                            }
                        }
                    )
                ) {
                    ForEach(NowPlayingViewModel.sleepPresets, id: \.label) { preset in
                        Text(preset.label).tag(preset.minutes)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Divider()

            Button("Jump to Current Track") {
                Task { await self.vm.scrollToNowPlayingTrack() }
            }
            .keyboardShortcut(KeyBindings.jumpToCurrentTrack)
            .disabled(self.vm.nowPlaying.nowPlayingTrackID == nil)

            Button("Go to Current Album") {
                Task { await self.vm.goToCurrentAlbum() }
            }
            .keyboardShortcut(KeyBindings.goToCurrentAlbum)
            .disabled(self.vm.nowPlaying.nowPlayingAlbumID == nil)

            Button("Go to Current Artist") {
                Task { await self.vm.goToCurrentArtist() }
            }
            .keyboardShortcut(KeyBindings.goToCurrentArtist)
            .disabled(self.vm.nowPlaying.nowPlayingArtistID == nil)
        }

        // Override Find so ⌘F focuses the toolbar search, not SwiftUI's no-op.
        CommandGroup(replacing: .textEditing) {
            Button("Find") {
                self.vm.requestSearchFocus()
            }
            .keyboardShortcut(KeyBindings.focusSearch)
        }

        self.trackCommands

        // Both items open dedicated in-app windows — no browser or external viewer.
        CommandGroup(replacing: .help) {
            Button("Bòcan Music Help") {
                self.openWindow(id: "bocan-help")
            }
            .keyboardShortcut("?", modifiers: .command)

            Button("Notices \u{26} Licences\u{2026}") {
                self.openWindow(id: "notices")
            }
            .help("View third-party licence notices for open-source components used by Bòcan")

            Divider()

            Button("Log Console") {
                self.openWindow(id: "log-console")
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .help("Open the in-app log console to view captured log entries")
        }

        self.toolsCommands
    }
}
