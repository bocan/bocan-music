import AppKit
import Library
import Persistence
import SwiftUI

// MARK: - PlaylistSidebarSection

/// Renders the "Playlists" section in the sidebar.
///
/// Hierarchy is flattened manually (rather than using `OutlineGroup`) so the
/// enclosing `List` can still drive a `selection` on `SidebarDestination`.
public struct PlaylistSidebarSection: View {
    @ObservedObject public var vm: PlaylistSidebarViewModel
    public let smartPlaylistService: SmartPlaylistService
    /// Hidden top-level sidebar sections for the header's restore submenu.
    public var hiddenSections: [SidebarSection]
    /// Called when the user hides the Playlists section from its header menu.
    public var onHideSection: (() -> Void)?
    /// Called when the user restores a single hidden section from the header menu.
    public var onShowSection: ((SidebarSection) -> Void)?
    /// Called when the user chooses to restore every hidden sidebar section.
    public var onShowAllSections: (() -> Void)?
    /// Called when the user opens Sidebar Settings from the header menu.
    public var onOpenSidebarSettings: (() -> Void)?

    @AppStorage("ui.sidebar.playlistsCollapsed") private var isCollapsed = false

    public init(
        vm: PlaylistSidebarViewModel,
        smartPlaylistService: SmartPlaylistService,
        hiddenSections: [SidebarSection] = [],
        onHideSection: (() -> Void)? = nil,
        onShowSection: ((SidebarSection) -> Void)? = nil,
        onShowAllSections: (() -> Void)? = nil,
        onOpenSidebarSettings: (() -> Void)? = nil
    ) {
        self.vm = vm
        self.smartPlaylistService = smartPlaylistService
        self.hiddenSections = hiddenSections
        self.onHideSection = onHideSection
        self.onShowSection = onShowSection
        self.onShowAllSections = onShowAllSections
        self.onOpenSidebarSettings = onOpenSidebarSettings
    }

    public var body: some View {
        Section {
            if !self.isCollapsed {
                if self.vm.nodes.isEmpty {
                    Text(localized: "No playlists yet")
                        .font(Typography.footnote)
                        .foregroundStyle(Color.textTertiary)
                        .padding(.vertical, 2)
                } else {
                    ForEach(self.vm.flattened(), id: \.node.id) { entry in
                        self.row(for: entry.node, depth: entry.depth)
                    }
                }
            }
        } header: {
            let header = HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.isCollapsed.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(localized: "Playlists")
                        Image(systemName: self.isCollapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.textTertiary)
                    }
                }
                .buttonStyle(.plain)
                .help(self.isCollapsed ? L10n.string("Expand Playlists") : L10n.string("Collapse Playlists"))
                .accessibilityLabel(self.isCollapsed ? L10n.string("Expand Playlists") : L10n.string("Collapse Playlists"))
                .accessibilityValue(self.isCollapsed ? L10n.string("Collapsed") : L10n.string("Expanded"))

                Spacer()
                Menu {
                    Button(L10n.string("New Playlist")) { self.vm.beginNewPlaylist() }
                    Button(L10n.string("New Smart Playlist")) { self.vm.beginNewSmartPlaylist() }
                    Button(L10n.string("New Folder")) { self.vm.beginNewFolder() }
                } label: {
                    Image(systemName: "plus")
                        .font(Typography.footnote)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.string("Create a new playlist, smart playlist, or folder"))
                .accessibilityLabel(L10n.string("New Playlist or Folder"))
                .accessibilityIdentifier(A11y.PlaylistSidebar.addButton)
            }
            .contentShape(Rectangle())
            // One element with named actions, so VoiceOver reaches both the
            // collapse and every item of the "+" menu (#596).
            .sidebarHeaderAccessibility(title: L10n.string("Playlists"), isExpanded: !self.isCollapsed) {
                withAnimation(.easeInOut(duration: 0.2)) { self.isCollapsed.toggle() }
            }
            .accessibilityAction(named: L10n.string("New Playlist")) { self.vm.beginNewPlaylist() }
            .accessibilityAction(named: L10n.string("New Smart Playlist")) { self.vm.beginNewSmartPlaylist() }
            .accessibilityAction(named: L10n.string("New Folder")) { self.vm.beginNewFolder() }

            if let onHideSection {
                header.contextMenu {
                    Button(L10n.string("New Playlist")) { self.vm.beginNewPlaylist() }
                    Button(L10n.string("New Smart Playlist")) { self.vm.beginNewSmartPlaylist() }
                    Button(L10n.string("New Folder")) { self.vm.beginNewFolder() }
                    Divider()
                    SidebarSectionVisibilityMenu(
                        section: .playlists,
                        hiddenSections: self.hiddenSections,
                        onHide: onHideSection,
                        onShow: { self.onShowSection?($0) },
                        onShowAll: { self.onShowAllSections?() },
                        onCustomize: self.onOpenSidebarSettings
                    )
                }
            } else {
                header
            }
        }
        // Load only if a startup trigger (LibraryViewModel setup / RootView spine)
        // has not already populated the tree; reload() also coalesces, so an
        // overlapping call here joins the in-flight fetch rather than duplicating it.
        .task {
            if !self.vm.isLoaded {
                await self.vm.reload()
            }
        }
        // NOTE: Sheet / confirmationDialog presentation modifiers MUST be
        // attached to the enclosing `List` (not this `Section`) — see
        // `View.playlistSidebarPresentations` below. SwiftUI replicates
        // modifiers attached to a `Section` once per row, which caused the
        // name-entry sheet to flicker N times where N == row count.
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(for node: PlaylistNode, depth: Int) -> some View {
        if node.kind == .folder {
            PlaylistFolderRow(node: node, depth: depth, vm: self.vm)
                .tag(SidebarDestination.folder(node.id))
        } else if node.kind == .smart {
            PlaylistRow(node: node, depth: depth, vm: self.vm)
                .tag(SidebarDestination.smartPlaylist(node.id))
        } else {
            PlaylistRow(node: node, depth: depth, vm: self.vm)
                .tag(SidebarDestination.playlist(node.id))
        }
    }
}

// MARK: - Presentation modifiers

/// Public extension that exposes the `playlistSidebarPresentations` modifier.
public extension View {
    /// Attaches the playlist-sidebar's sheets and confirmation dialogs to a
    /// non-collection ancestor view (typically the enclosing `List`).
    ///
    /// These modifiers must NOT be attached to `PlaylistSidebarSection`
    /// directly: SwiftUI replicates modifiers placed on a `Section` once per
    /// row in the section's content, causing presentation animations to
    /// fire N times where N is the row count.
    func playlistSidebarPresentations(
        vm: PlaylistSidebarViewModel,
        smartPlaylistService: SmartPlaylistService
    ) -> some View {
        modifier(PlaylistSidebarPresentationsModifier(
            vm: vm,
            smartPlaylistService: smartPlaylistService
        ))
    }
}

private struct PlaylistSidebarPresentationsModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel
    let smartPlaylistService: SmartPlaylistService

    func body(content: Content) -> some View {
        content
            .modifier(PlaylistSidebarSurfacePrewarmModifier())
            .modifier(NewPlaylistSheetModifier(vm: self.vm))
            .modifier(NewFolderSheetModifier(vm: self.vm))
            .modifier(NewSmartPlaylistSheetModifier(vm: self.vm, smartPlaylistService: self.smartPlaylistService))
            .modifier(RenameSheetModifier(vm: self.vm))
            .modifier(AccentColorSheetModifier(vm: self.vm))
            .modifier(DeleteDialogsModifier(vm: self.vm))
            .modifier(SidebarErrorAlertModifier(vm: self.vm))
    }
}

private struct PlaylistSidebarSurfacePrewarmModifier: ViewModifier {
    @State private var didSchedule = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !self.didSchedule else { return }
            self.didSchedule = true
            Task { @MainActor in
                PlaylistSidebarSurfacePrewarmer.prewarmOnce()
            }
        }
    }
}

@MainActor
private enum PlaylistSidebarSurfacePrewarmer {
    private static var didPrewarm = false

    static func prewarmOnce() {
        guard !self.didPrewarm else { return }
        self.didPrewarm = true

        // Warm commonly-lazy AppKit work (font + first NSWindow-backed surface)
        // off-screen so first visible sheet/dialog presentation is less likely to
        // stall audio render callbacks during active playback.
        // Use preferredFont so the warm-up exercises the same code path as real cells.
        _ = NSFont.preferredFont(forTextStyle: .body)
        let host = NSHostingView(rootView: Color.clear.frame(width: 1, height: 1))
        let panel = NSPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: 16, height: 16),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        panel.contentView = host
        panel.orderFront(nil)
        panel.orderOut(nil)
        panel.close()

        // ADR-009 surfaces (`NewSmartPlaylistSheet`, `RuleBuilderView`,
        // `SmartPresetPickerView`) are also first-presented during playback.
        // Warm their common text/menu infrastructure in the same launch pass.
        SmartPlaylistSurfacePrewarmer.prewarmOnce()
    }
}

private struct NewPlaylistSheetModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { self.vm.isPresentingNewPlaylist },
            set: { self.vm.isPresentingNewPlaylist = $0 }
        )) {
            NewPlaylistSheet(
                kind: .playlist,
                isPresented: Binding(
                    get: { self.vm.isPresentingNewPlaylist },
                    set: { self.vm.isPresentingNewPlaylist = $0 }
                ),
                parentID: self.vm.newPlaylistParent
            ) { name in
                await self.vm.createPlaylist(name: name)
            }
        }
    }
}

private struct NewFolderSheetModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { self.vm.isPresentingNewFolder },
            set: { self.vm.isPresentingNewFolder = $0 }
        )) {
            NewPlaylistSheet(
                kind: .folder,
                isPresented: Binding(
                    get: { self.vm.isPresentingNewFolder },
                    set: { self.vm.isPresentingNewFolder = $0 }
                ),
                parentID: self.vm.newPlaylistParent
            ) { name in
                await self.vm.createFolder(name: name)
            }
        }
    }
}

private struct NewSmartPlaylistSheetModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel
    let smartPlaylistService: SmartPlaylistService

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { self.vm.isPresentingNewSmartPlaylist },
            set: { self.vm.isPresentingNewSmartPlaylist = $0 }
        )) {
            NewSmartPlaylistSheet(
                service: self.smartPlaylistService
            ) { _ in
                await self.vm.reload()
                self.vm.isPresentingNewSmartPlaylist = false
            }
        }
    }
}

private struct RenameSheetModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { self.vm.renameTarget },
            set: { self.vm.renameTarget = $0 }
        )) { _ in
            RenamePlaylistSheet(target: Binding(
                get: { self.vm.renameTarget },
                set: { self.vm.renameTarget = $0 }
            )) { node, newName in
                await self.vm.rename(node, to: newName)
            }
        }
    }
}

private struct DeleteDialogsModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                L10n.string("Delete Playlist"),
                isPresented: Binding(
                    get: { self.vm.deleteTarget != nil },
                    set: { newValue in
                        if !newValue {
                            self.vm.deleteTarget = nil
                        }
                    }
                ),
                presenting: self.vm.deleteTarget
            ) { target in
                Button(L10n.string("Delete"), role: .destructive) {
                    Task { await self.vm.delete(target) }
                }
                Button(L10n.string("Cancel"), role: .cancel) {
                    self.vm.deleteTarget = nil
                }
            } message: { target in
                Text(localized: "Delete \"\(target.name)\"? Tracks remain in your library.")
            }
            .confirmationDialog(
                L10n.string("Delete Folder and Contents"),
                isPresented: Binding(
                    get: { self.vm.deleteRecursiveTarget != nil },
                    set: { newValue in
                        if !newValue {
                            self.vm.deleteRecursiveTarget = nil
                        }
                    }
                ),
                presenting: self.vm.deleteRecursiveTarget
            ) { target in
                Button(L10n.string("Delete Folder and Contents"), role: .destructive) {
                    Task { await self.vm.delete(target, recursive: true) }
                }
                Button(L10n.string("Cancel"), role: .cancel) {
                    self.vm.deleteRecursiveTarget = nil
                }
            } message: { target in
                Text(localized: """
                Delete "\(target.name)" and all playlists inside it? \
                This cannot be undone. Tracks remain in your library.
                """)
            }
    }
}

private struct AccentColorSheetModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { self.vm.accentColorTarget },
            set: { self.vm.accentColorTarget = $0 }
        )) { node in
            AccentColorSheet(node: node) { hex in
                await self.vm.setAccentColor(hex, for: node.id)
            }
        }
    }
}

private struct SidebarErrorAlertModifier: ViewModifier {
    @ObservedObject var vm: PlaylistSidebarViewModel

    func body(content: Content) -> some View {
        content.alert(
            L10n.string("Playlist Error"),
            isPresented: Binding(
                get: { self.vm.lastError != nil },
                set: {
                    if !$0 {
                        self.vm.lastError = nil
                    }
                }
            )
        ) {
            Button(L10n.string("OK")) { self.vm.lastError = nil }
        } message: {
            Text(self.vm.lastError ?? "")
        }
    }
}
