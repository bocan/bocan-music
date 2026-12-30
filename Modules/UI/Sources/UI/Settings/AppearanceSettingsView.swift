import SwiftUI

// MARK: - AppearanceSettingsView

public struct AppearanceSettingsView: View {
    @AppStorage("appearance.colorScheme") private var colorScheme = "system"
    @AppStorage("appearance.accentColor") private var accentColor = "system"
    @AppStorage("appearance.rowDensity") private var rowDensity = "spacious"
    private var sidebarVisibility = SidebarSectionVisibilityStorage()
    @AppStorage(QueuePane.showInSidePaneKey) private var showQueueInSidePane = false

    public init() {}

    public var body: some View {
        Form {
            Section(L10n.string("Theme")) {
                Picker(L10n.string("Appearance"), selection: self.$colorScheme) {
                    Text(localized: "System").tag("system")
                    Text(localized: "Light").tag("light")
                    Text(localized: "Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .help(L10n.string(
                    "System follows your macOS system appearance setting. Light or Dark overrides it for Bòcan only."
                ))
            }

            Section(L10n.string("Accent Colour")) {
                AccentPaletteView(selection: self.$accentColor)
            }

            Section(L10n.string("Layout")) {
                Picker(L10n.string("Row density"), selection: self.$rowDensity) {
                    Text(localized: "Compact").tag("compact")
                    Text(localized: "Regular").tag("regular")
                    Text(localized: "Spacious").tag("spacious")
                }
                .pickerStyle(.segmented)
                .help(L10n.string("Compact fits more tracks on screen; Spacious is easier to read at a distance."))

                Toggle(L10n.string("Show Up Next in side pane"), isOn: self.$showQueueInSidePane)
                    .help(L10n.string(
                        "Moves Up Next out of the sidebar and opens it in the right-hand side pane alongside your library."
                    ))
                    .accessibilityIdentifier(A11y.QueuePane.showInSidePaneToggle)
            }

            Section(L10n.string("Sidebar Sections")) {
                Toggle(SidebarSection.localLibrary.title, isOn: self.sidebarVisibility.$localLibrary)
                    .help(SidebarSection.localLibrary.toggleHelp)
                    .accessibilityIdentifier(SidebarSection.localLibrary.settingsIdentifier)
                Toggle(SidebarSection.sources.title, isOn: self.sidebarVisibility.$sources)
                    .help(SidebarSection.sources.toggleHelp)
                    .accessibilityIdentifier(SidebarSection.sources.settingsIdentifier)
                Toggle(SidebarSection.recents.title, isOn: self.sidebarVisibility.$recents)
                    .help(SidebarSection.recents.toggleHelp)
                    .accessibilityIdentifier(SidebarSection.recents.settingsIdentifier)
                Toggle(SidebarSection.queue.title, isOn: self.sidebarVisibility.$queue)
                    .help(SidebarSection.queue.toggleHelp)
                    .accessibilityIdentifier(SidebarSection.queue.settingsIdentifier)
                Toggle(SidebarSection.playlists.title, isOn: self.sidebarVisibility.$playlists)
                    .help(SidebarSection.playlists.toggleHelp)
                    .accessibilityIdentifier(SidebarSection.playlists.settingsIdentifier)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.string("Appearance"))
    }
}
