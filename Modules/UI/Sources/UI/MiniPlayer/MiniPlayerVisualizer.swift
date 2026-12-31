import SwiftUI

// MARK: - MiniPlayerVisualizer

/// Square visualizer layout: the active visualizer fills the background
/// instead of album artwork, with the same gradient-and-controls overlay
/// as `MiniPlayerSquare`.
struct MiniPlayerVisualizer: View {
    @ObservedObject var vm: MiniPlayerViewModel
    @EnvironmentObject private var visualizerVM: VisualizerViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage("appearance.reduceMotion") private var appReduceMotion = false
    @State private var overlayTrigger = 0

    private var reduceMotion: Bool {
        self.systemReduceMotion || self.appReduceMotion
    }

    private var np: NowPlayingViewModel {
        self.vm.nowPlaying
    }

    private var trackSubtitle: String? {
        let parts = [self.np.artist, self.np.album]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " – ")
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Full-bleed visualizer background — replaced with a static tint when reduce-motion is on.
            if self.reduceMotion {
                Color.bgSecondary
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            } else {
                VisualizerHost(vm: self.visualizerVM)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            }

            // Hover-revealed mode/palette steppers, top-left. The mini player's own
            // chrome pill (layout / pin / dismiss) sits at the top-right, so the
            // steppers go on the left to stay clear of it and below the traffic
            // lights. Only shown when the live visualizer is running.
            if !self.reduceMotion {
                VisualizerControlOverlay(
                    vm: self.visualizerVM,
                    reduceMotion: self.reduceMotion,
                    compact: true,
                    refreshTrigger: self.overlayTrigger
                )
                .padding(.top, 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // Floating Liquid Glass control card (identical to MiniPlayerSquare)
            VStack(spacing: 0) {
                Spacer()

                self.controls
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .liquidGlassCard(cornerRadius: 14)
                    .padding(10)
            }
        }
        .onHover { _ in self.overlayTrigger += 1 }
        .onAppear { self.visualizerVM.start() }
        .onDisappear { self.visualizerVM.stop() }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 6) {
            VStack(spacing: 2) {
                MarqueeText(
                    self.np.title.isEmpty ? L10n.string("Not playing") : self.np.title,
                    font: .system(size: 13, weight: .semibold),
                    foregroundStyle: Color.textPrimary
                )

                if let subtitle = self.trackSubtitle {
                    MarqueeText(
                        subtitle,
                        font: .system(size: 11),
                        foregroundStyle: Color.textSecondary
                    )
                }
            }

            // Thin scrubber
            PlaybackPositionSlider(nowPlaying: self.np, style: PositionSliderStyle())

            // Transport
            MiniPlayerTransport(
                np: self.np,
                musicLayout: .full,
                palette: .standard,
                identifiers: .miniPlayer,
                openInfoWindow: { self.openWindow(id: "track-info") },
                spacing: 16,
                secondarySize: 16,
                primarySize: 22,
                accentSize: 13
            )
        }
    }
}
