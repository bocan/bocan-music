import AppKit
import SwiftUI

// MARK: - MiniPlayerSquare

/// Square artwork-first layout: used when width ≥ 220 and height ≥ 220.
struct MiniPlayerSquare: View {
    @ObservedObject var vm: MiniPlayerViewModel
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.openWindow) private var openWindow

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
            // Full-bleed artwork background
            self.artworkBackground

            // Soft top scrim keeps traffic lights and glass chrome legible over bright covers
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.45), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 44)
                .allowsHitTesting(false)

                Spacer()

                self.controls
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .liquidGlassCard(cornerRadius: 14)
                    .padding(10)
            }
        }
    }

    // MARK: - Sub-views

    private var artworkBackground: some View {
        Color.clear
            .overlay {
                if let img = self.np.artwork {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    GradientPlaceholder(seed: 2)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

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
