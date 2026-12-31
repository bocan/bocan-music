import AppKit
import Playback
import SwiftUI

// MARK: - QueuePane

/// Resizable right-side overlay pane displaying the Up Next queue, sharing the
/// trailing slot with ``LyricsPane`` and ``VisualizerPane``.
public struct QueuePane: View {
    /// `UserDefaults` key storing whether the Up Next side pane is open.
    public static let visibleKey = "queue.paneVisible"
    /// `UserDefaults` key storing whether Up Next is moved from the sidebar into the side pane.
    public static let showInSidePaneKey = "queue.showInSidePane"
    /// `UserDefaults` key storing the persisted width of the Up Next side pane.
    public static let widthKey = "queue.paneWidth"

    // MARK: - Dependencies

    /// Root library view model backing queue rows, actions, and drops.
    @ObservedObject public var vm: LibraryViewModel
    /// Binding controlling whether the Up Next side pane is presented.
    @Binding public var isPresented: Bool

    // MARK: - State

    @AppStorage(Self.widthKey) private var paneWidth: Double = 300
    @State private var resizeDragStart: Double?
    @State private var upcomingCount = 0
    @State private var remainingDuration: TimeInterval = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    // MARK: - Init

    /// Creates an Up Next side pane bound to `isPresented`.
    public init(vm: LibraryViewModel, isPresented: Binding<Bool>) {
        self.vm = vm
        self._isPresented = isPresented
    }

    // MARK: - Body

    public var body: some View {
        if self.isPresented {
            VStack(spacing: 0) {
                self.header
                Divider()
                QueueView(vm: self.vm, showsGenre: false, setsNavigationTitle: false)
                    .scrollContentBackground(.hidden)
            }
            .frame(width: self.paneWidth)
            .background {
                if self.reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Color.clear.background(.ultraThinMaterial)
                }
            }
            .overlay(alignment: .leading) {
                self.resizeHandle
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(A11y.QueuePane.pane)
            .accessibilityLabel(L10n.string("Up Next pane"))
            .transition(self.reduceMotion ? .opacity : .move(edge: .trailing))
            .task {
                await self.refreshSummary()
                await self.observeQueueChanges()
            }
        }
    }

    // MARK: - Sub-views

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(localized: "Up Next")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                if self.upcomingCount > 0 {
                    Text(localized: "\(self.upcomingCount) songs")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }

                Spacer()

                Button {
                    Task { await self.vm.requestClearQueue() }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .disabled(!self.vm.nowPlaying.hasCurrentItem)
                .help(L10n.string("Clear all tracks from the queue (⌘⇧⌫)"))
                .accessibilityLabel(L10n.string("Clear queue"))
                .accessibilityIdentifier(A11y.QueuePane.clearButton)

                Button {
                    if self.reduceMotion {
                        self.isPresented = false
                    } else {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            self.isPresented = false
                        }
                    }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help(L10n.string("Close Up Next pane"))
                .accessibilityLabel(L10n.string("Close Up Next pane"))
                .accessibilityIdentifier(A11y.QueuePane.closeButton)
            }

            if self.upcomingCount > 0, self.remainingDuration > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(localized: "\(Formatters.duration(self.remainingDuration)) remaining")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var resizeHandle: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.clear)
                .frame(width: 6)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if self.resizeDragStart == nil {
                                self.resizeDragStart = self.paneWidth
                            }
                            let newWidth = (self.resizeDragStart ?? self.paneWidth) - value.translation.width
                            self.paneWidth = max(220, min(600, newWidth))
                        }
                        .onEnded { _ in self.resizeDragStart = nil }
                )
                .onHover { hovering in
                    if hovering {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            Divider()
        }
    }

    // MARK: - Summary updates

    private func refreshSummary() async {
        guard let qp = self.vm.queuePlayer else {
            self.upcomingCount = 0
            self.remainingDuration = 0
            return
        }
        let items = await qp.queue.items
        let currentIndex = await qp.queue.currentIndex
        let start = currentIndex.flatMap { items.indices.contains($0) ? $0 : nil } ?? 0
        let slice = items[start...]
        self.upcomingCount = slice.count
        self.remainingDuration = slice.reduce(0) { $0 + max(0, $1.duration) }
    }

    private func observeQueueChanges() async {
        guard let queue = self.vm.queuePlayer?.queue else { return }
        for await _ in await queue.changes() {
            await self.refreshSummary()
        }
    }
}

// MARK: - TrailingSidePane

/// Hosts the main window's single trailing slot shared by Visualizer, Up Next,
/// and Lyrics, keeping mutual exclusivity even when toggled from menus or Settings.
struct TrailingSidePane: View {
    @ObservedObject var vm: LibraryViewModel
    /// Plain reference: keeps this container off the synced lyric line publish path (#456).
    let lyricsVM: LyricsViewModel
    @ObservedObject var visualizerVM: VisualizerViewModel
    @Binding var lyricsPaneVisible: Bool
    @Binding var queuePaneVisible: Bool
    @Binding var visualizerPaneVisible: Bool
    @Binding var showQueueInSidePane: Bool

    var body: some View {
        Group {
            if self.visualizerPaneVisible {
                VisualizerPane(vm: self.visualizerVM, nowPlayingVM: self.vm.nowPlaying)
            } else if self.queuePaneVisible {
                QueuePane(vm: self.vm, isPresented: self.$queuePaneVisible)
            } else {
                // Pass the model, never `nowPlaying.position`: a position read
                // here makes this whole body a dependent of the 0.5 s tick, and
                // every child that cannot prove itself unchanged re-runs with it,
                // down to the songs table re-diffing every row (#450).
                LyricsPane(vm: self.lyricsVM, nowPlaying: self.vm.nowPlaying) { pos in
                    Task { await self.vm.nowPlaying.scrub(to: pos) }
                }
            }
        }
        .onChange(of: self.lyricsPaneVisible) { _, isVisible in
            if isVisible, self.queuePaneVisible {
                self.queuePaneVisible = false
            }
        }
        .onChange(of: self.visualizerPaneVisible) { _, isVisible in
            if isVisible, self.queuePaneVisible {
                self.queuePaneVisible = false
            }
        }
        .onChange(of: self.showQueueInSidePane) { _, enabled in
            guard enabled else { return }
            self.lyricsPaneVisible = false
            self.visualizerPaneVisible = false
            self.queuePaneVisible = true
            if self.vm.selectedDestination == .upNext {
                Task { await self.vm.selectDestination(.songs) }
            }
        }
    }
}
