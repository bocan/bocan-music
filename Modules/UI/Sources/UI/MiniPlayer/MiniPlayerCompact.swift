import AppKit
import SwiftUI

// MARK: - MiniPlayerCompact

/// Horizontal compact layout: thumbnail | title+artist | transport+scrubber.
/// Used when width ≥ 300 and height < 220.
struct MiniPlayerCompact: View {
    @ObservedObject var vm: MiniPlayerViewModel
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("appearance.accentColor") private var accentColorKey = "system"

    private var np: NowPlayingViewModel {
        self.vm.nowPlaying
    }

    var body: some View {
        HStack(spacing: 12) {
            self.artworkThumbnail

            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(
                    self.np.title.isEmpty ? L10n.string("Not playing") : self.np.title,
                    font: .system(size: 12, weight: .semibold),
                    foregroundStyle: self.np.title.isEmpty ? Color.textSecondary : Color.textPrimary
                )

                if !self.np.artist.isEmpty {
                    MarqueeText(
                        self.np.artist,
                        font: .system(size: 11),
                        foregroundStyle: Color.textSecondary
                    )
                }
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)

            MiniPlayerTransport(
                np: self.np,
                musicLayout: .full,
                identifiers: .miniPlayer,
                openInfoWindow: { self.openWindow(id: "track-info") },
                spacing: 12,
                secondarySize: 14,
                primarySize: 18,
                accentSize: 12
            )

            self.scrubberStack
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Sub-views

    private var artworkThumbnail: some View {
        Group {
            if let img = self.np.artwork {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                GradientPlaceholder(seed: 1)
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.separatorAdaptive, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
        .accessibilityHidden(true)
    }

    private var scrubberStack: some View {
        PlaybackPositionSlider(
            nowPlaying: self.np,
            style: PositionSliderStyle(rebuildKey: self.accentColorKey)
        ) { slider, position in
            VStack(spacing: 2) {
                slider
                    .frame(width: 112)

                HStack {
                    Text(Formatters.duration(position))
                    Spacer()
                    Text(Formatters.duration(self.np.duration))
                }
                .scaledSystemFont(size: 9)
                .foregroundStyle(Color.textTertiary)
                .frame(width: 112)
                .monospacedDigit()
                // Truncate rather than wrap the pair onto a second line (#563).
                .lineLimit(1)
            }
        }
    }
}
