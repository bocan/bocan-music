import SwiftUI

// MARK: - MenuBarExtraScene

/// Content for the optional menu-bar extra popover.
///
/// Shows artwork, title/artist, and basic transport controls.
/// The icon in the menu bar reflects playback state.
///
/// Wire up in `BocanApp`:
/// ```swift
/// if showMenuBarExtra {
///     MenuBarExtra("Bòcan", systemImage: "music.note") {
///         MenuBarExtraScene(vm: nowPlayingVM)
///     }
///     .menuBarExtraStyle(.window)
/// }
/// ```
public struct MenuBarExtraScene: View {
    public var vm: NowPlayingViewModel
    @Environment(\.openWindow) private var openWindow

    public init(vm: NowPlayingViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 12) {
            // Artwork
            Group {
                if let img = self.vm.artwork {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    GradientPlaceholder(seed: 3)
                }
            }
            .frame(width: 160, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.separatorAdaptive, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .accessibilityHidden(true)

            // Track info
            VStack(spacing: 3) {
                MarqueeText(
                    self.vm.title.isEmpty ? L10n.string("Not playing") : self.vm.title,
                    font: .headline,
                    foregroundStyle: Color.primary
                )

                if !self.vm.artist.isEmpty {
                    MarqueeText(
                        self.vm.artist,
                        font: .subheadline,
                        foregroundStyle: Color.secondary
                    )
                }
            }
            .frame(maxWidth: .infinity)

            // Scrubber
            if self.vm.duration > 0 {
                PlaybackPositionSlider(
                    nowPlaying: self.vm,
                    style: PositionSliderStyle(
                        controlSize: .small,
                        help: L10n.string("Drag to move through the track.")
                    )
                ) { slider, position in
                    VStack(spacing: 3) {
                        slider
                        HStack {
                            Text(Formatters.duration(position))
                            Spacer()
                            Text(Formatters.duration(self.vm.duration))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }

            // Transport
            HStack(spacing: 16) {
                Button {
                    Task { await self.vm.previous() }
                } label: {
                    Image(systemName: "backward.fill")
                        .scaledSystemFont(size: 14, weight: .semibold)
                }
                .buttonStyle(GlassPaneIconButtonStyle())
                .help(L10n.string("Within first 3 seconds: previous track · After 3 seconds: restart current track"))
                .accessibilityLabel(L10n.string("Previous or restart"))

                Button {
                    Task { await self.vm.playPause() }
                } label: {
                    Image(systemName: self.vm.isPlaying ? "pause.fill" : "play.fill")
                        .scaledSystemFont(size: 18, weight: .bold)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Color.primary.opacity(0.10)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(self.vm.isPlaying ? L10n.string("Pause") : L10n.string("Play"))
                .accessibilityLabel(self.vm.isPlaying ? L10n.string("Pause") : L10n.string("Play"))

                Button {
                    Task { await self.vm.next() }
                } label: {
                    Image(systemName: "forward.fill")
                        .scaledSystemFont(size: 14, weight: .semibold)
                }
                .buttonStyle(GlassPaneIconButtonStyle())
                .help(L10n.string("Next track."))
                .accessibilityLabel(L10n.string("Next"))
            }

            GlassPaneHairline()

            Button {
                self.openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Text(localized: "Show Bòcan")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help(L10n.string("Brings the main window to the front."))
        }
        .padding(16)
        .frame(width: 240)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Bòcan mini controls"))
    }
}
