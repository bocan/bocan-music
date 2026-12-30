import SwiftUI

// MARK: - MainToolbarItems

/// The main window's navigation-placement toolbar group: history, the view
/// toggles (mini player, lyrics, visualizer, Immersive Mode) and Identify
/// Track. Split out of ``BocanRootView`` to keep that file under the length
/// cap. A plain struct: the root re-evaluates on every value it passes in,
/// so the labels and enablement stay live without wrappers here.
struct MainToolbarItems: ToolbarContent {
    let vm: LibraryViewModel
    let miniPlayerOpen: Bool
    let toggleMiniPlayer: () -> Void
    @Binding var lyricsPaneVisible: Bool
    @Binding var queuePaneVisible: Bool
    @Binding var visualizerPaneVisible: Bool
    /// Immersive Mode (ADR-089) is its own window; the root opens or
    /// dismisses it, and `immersiveOpen` mirrors the window's state.
    let immersiveOpen: Bool
    let toggleImmersive: () -> Void
    let reduceMotion: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button(L10n.string("Back"), systemImage: "chevron.left") {
                Task { await self.vm.goBack() }
            }
            .disabled(!self.vm.canGoBack)
            .help(L10n.string("Back (⌘[)"))
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityIdentifier(A11y.Toolbar.back)

            Button(L10n.string("Forward"), systemImage: "chevron.right") {
                Task { await self.vm.goForward() }
            }
            .disabled(!self.vm.canGoForward)
            .help(L10n.string("Forward (⌘])"))
            .keyboardShortcut("]", modifiers: .command)
            .accessibilityIdentifier(A11y.Toolbar.forward)

            Button(
                self.miniPlayerOpen ? L10n.string("Hide Mini Player") : L10n.string("Show Mini Player"),
                systemImage: "pip.enter"
            ) {
                self.toggleMiniPlayer()
            }
            .help(L10n.string("Toggle mini player (⌥⌘M)"))
            .accessibilityIdentifier(A11y.Toolbar.miniPlayerToggle)

            Button(
                self.lyricsPaneVisible ? L10n.string("Hide Lyrics") : L10n.string("Show Lyrics"),
                systemImage: "text.quote"
            ) {
                self.toggleTrailingPane(
                    self.$lyricsPaneVisible,
                    closing: [self.$queuePaneVisible, self.$visualizerPaneVisible]
                )
            }
            .foregroundStyle(self.lyricsPaneVisible ? Color.accentColor : Color.primary)
            .help(L10n.string("Toggle lyrics pane (⌥⌘L)"))
            .accessibilityIdentifier(A11y.Toolbar.lyricsToggle)

            Button(
                self.queuePaneVisible ? L10n.string("Hide Up Next") : L10n.string("Show Up Next"),
                systemImage: "list.bullet.indent"
            ) {
                self.toggleTrailingPane(
                    self.$queuePaneVisible,
                    closing: [self.$lyricsPaneVisible, self.$visualizerPaneVisible]
                )
            }
            .foregroundStyle(self.queuePaneVisible ? Color.accentColor : Color.primary)
            .help(L10n.string("Toggle Up Next side pane (⌥⌘U)"))
            .accessibilityIdentifier(A11y.QueuePane.toolbarToggle)

            Button(
                self.visualizerPaneVisible ? L10n.string("Hide Visualizer") : L10n.string("Show Visualizer"),
                // Spectrum-bars glyph, distinct from the waveform +
                // magnifier used by Identify Track right beside it.
                systemImage: "chart.bar.xaxis"
            ) {
                self.toggleTrailingPane(
                    self.$visualizerPaneVisible,
                    closing: [self.$lyricsPaneVisible, self.$queuePaneVisible]
                )
            }
            .foregroundStyle(self.visualizerPaneVisible ? Color.accentColor : Color.primary)
            .help(L10n.string("Toggle visualizer pane (⇧⌘V)"))
            .accessibilityIdentifier(A11y.Toolbar.visualizerToggle)

            Button(
                self.immersiveOpen ? L10n.string("Exit Immersive Mode") : L10n.string("Enter Immersive Mode"),
                systemImage: "rectangle.split.3x1"
            ) {
                self.toggleImmersive()
            }
            .help(L10n.string("Toggle Immersive Mode (⇧⌘I)"))
            .accessibilityIdentifier(A11y.Toolbar.immersiveToggle)

            Button(L10n.string("Identify Track"), systemImage: "waveform.badge.magnifyingglass") {
                self.vm.showIdentifyTrackForCurrentSelection()
            }
            .disabled(!self.vm.hasSingleTrackSelection)
            .help(L10n.string("Identify track using AcoustID (⌘⌥I)"))
            .accessibilityIdentifier(A11y.Toolbar.identifyTrack)
        }
    }

    /// Toggles one trailing pane and closes the others with the same short
    /// fade the panes always used, unless Reduce Motion is on.
    private func toggleTrailingPane(_ target: Binding<Bool>, closing others: [Binding<Bool>]) {
        let apply = {
            let opening = !target.wrappedValue
            if opening {
                for other in others where other.wrappedValue {
                    other.wrappedValue = false
                }
            }
            target.wrappedValue = opening
        }
        if self.reduceMotion {
            apply()
        } else {
            withAnimation(.easeInOut(duration: 0.2), apply)
        }
    }
}
