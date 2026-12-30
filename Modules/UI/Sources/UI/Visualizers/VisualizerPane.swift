import SwiftUI

// MARK: - VisualizerPane

/// Right-side overlay pane showing the visualizer, mutually exclusive with `LyricsPane`.
///
/// Embed this as a trailing overlay inside `BocanRootView`, replacing `LyricsPane`
/// when `visualizer.paneVisible` is `true`.
public struct VisualizerPane: View {
    // MARK: - Dependencies

    @ObservedObject public var vm: VisualizerViewModel

    public var nowPlayingVM: NowPlayingViewModel

    // MARK: - State

    @AppStorage("visualizer.paneWidth") private var paneWidth: Double = 300
    @AppStorage("visualizer.paneVisible") private var paneVisible = false
    @State private var overlayTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Init

    public init(vm: VisualizerViewModel, nowPlayingVM: NowPlayingViewModel) {
        self.vm = vm
        self.nowPlayingVM = nowPlayingVM
    }

    // MARK: - Body

    public var body: some View {
        if self.paneVisible {
            ZStack(alignment: .top) {
                ZStack(alignment: .topLeading) {
                    VisualizerHost(vm: self.vm)
                    NowPlayingOverlay(
                        title: self.nowPlayingVM.title,
                        artist: self.nowPlayingVM.artist,
                        album: self.nowPlayingVM.album,
                        fadeAfter: 3,
                        refreshTrigger: self.overlayTrigger
                    )
                    .padding(.top, 44)
                    VisualizerControlOverlay(
                        vm: self.vm,
                        reduceMotion: self.reduceMotion,
                        fadeAfter: 3,
                        refreshTrigger: self.overlayTrigger
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .onHover { _ in self.overlayTrigger += 1 }

                self.header
            }
            .frame(width: self.paneWidth)
            // ignoresSafeAreaEdges: [] — the ShapeStyle background form
            // defaults to .all, which paints the black up through the top
            // safe area, i.e. under the toolbar and native tab strip in a
            // regular window (fullscreen has no top safe area, hiding the
            // bug there). The pane must stay inside its own frame.
            .background(Color.black, ignoresSafeAreaEdges: [])
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.separatorAdaptive, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
            .overlay(alignment: .leading) {
                GlassPaneResizeHandle(paneWidth: self.$paneWidth, onDarkCanvas: true)
            }
            .padding(.top, 2)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            // .contain, not the default: setting both a label and an
            // identifier on a compound container implicitly combines its
            // children, silently overriding their own separately-set
            // identifiers (the close button's, the host's, the mode/palette
            // steppers') with this one (ADR-084).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(A11y.Visualizer.pane)
            .accessibilityLabel(L10n.string("Visualizer pane, \(self.vm.mode.displayName)"))
            .transition(self.reduceMotion ? .opacity : .move(edge: .trailing))
            .onAppear { self.vm.start() }
            .onDisappear { self.vm.stop() }
        }
    }

    // MARK: - Sub-views

    private var header: some View {
        HStack(spacing: 8) {
            Text(localized: "Visualizer")
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            Button {
                self.openWindow(id: "visualizer-fullscreen")
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(GlassPaneIconButtonStyle(onDarkCanvas: true))
            .help(L10n.string("Open fullscreen visualizer (⌘⇧F)"))
            .accessibilityLabel(L10n.string("Open fullscreen visualizer"))

            Button {
                if self.reduceMotion {
                    self.paneVisible = false
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.paneVisible = false
                    }
                }
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(GlassPaneIconButtonStyle(onDarkCanvas: true))
            .help(L10n.string("Close visualizer pane"))
            .accessibilityLabel(L10n.string("Close visualizer pane"))
            .accessibilityIdentifier(A11y.Visualizer.closeButton)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.62), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    @Environment(\.openWindow) private var openWindow
}
