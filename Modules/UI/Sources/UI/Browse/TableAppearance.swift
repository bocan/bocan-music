import AppKit
import SwiftUI

// MARK: - GlassTableScrollView

/// `NSScrollView` subclass that keeps AppKit's automatic top inset intact
/// while guaranteeing enough bottom clearance for the last row to scroll above
/// the floating `NowPlayingStrip`.
@MainActor
final class GlassTableScrollView: NSScrollView {
    var minimumBottomInset: CGFloat = Theme.nowPlayingStripHeight + 18

    override func tile() {
        super.tile()
        var insets = self.contentView.contentInsets
        if insets.bottom < self.minimumBottomInset {
            insets.bottom = self.minimumBottomInset
            self.contentView.contentInsets = insets
        }
    }
}

// MARK: - TableAppearance

/// Shared Liquid Glass surface, row, header, and typography styling for all
/// four AppKit song tables (local library, Subsonic, Jellyfin, and History).
@MainActor
enum TableAppearance {
    static let rowViewIdentifier = NSUserInterfaceItemIdentifier("bocan.glassTableRow")

    /// Configures a scroll view and table view to sit transparently inside the
    /// window's translucent Liquid Glass surface with inset pill rows.
    static func configure(scrollView: NSScrollView, tableView: NSTableView) {
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = true

        tableView.backgroundColor = .clear
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.intercellSpacing = NSSize(width: 8, height: 2)
        let existingHeader = tableView.headerView
        let header = GlassTableHeaderView(
            frame: existingHeader?.frame ?? NSRect(x: 0, y: 0, width: 0, height: 26)
        )
        // Every table builds its column Show/Hide menu on the old header before
        // calling configure; the replacement header must keep it.
        header.menu = existingHeader?.menu
        tableView.headerView = header
    }

    /// Replaces each column's header cell with a borderless translucent cell
    /// while preserving its title, alignment, and accessibility label.
    static func applyHeaderCells(to tableView: NSTableView) {
        for column in tableView.tableColumns {
            let alignment = column.headerCell.alignment
            let label = column.headerCell.accessibilityLabel() ?? column.title
            let cell = GlassTableHeaderCell(textCell: column.title)
            cell.alignment = alignment
            cell.setAccessibilityLabel(label)
            column.headerCell = cell
        }
    }

    /// Returns the row height for the persisted `appearance.rowDensity` value.
    static func rowHeight(for density: String?) -> CGFloat {
        switch density {
        case "compact":
            24

        case "spacious":
            40

        default:
            32
        }
    }

    /// Reuses or allocates a `GlassTableRowView` configured for `row`.
    static func makeRowView(
        in tableView: NSTableView,
        row: Int,
        isNowPlaying: Bool = false
    ) -> GlassTableRowView {
        let rowView = (tableView.makeView(withIdentifier: Self.rowViewIdentifier, owner: nil) as? GlassTableRowView)
            ?? GlassTableRowView()
        rowView.identifier = Self.rowViewIdentifier
        rowView.isAlternateRow = row % 2 == 1
        rowView.isNowPlaying = isNowPlaying
        return rowView
    }

    /// Updates `isNowPlaying` on every currently materialized row view.
    static func refreshNowPlayingRows(in tableView: NSTableView, isNowPlaying: (Int) -> Bool) {
        tableView.enumerateAvailableRowViews { rowView, row in
            if let glassRow = rowView as? GlassTableRowView {
                glassRow.isNowPlaying = isNowPlaying(row)
            }
        }
    }

    // MARK: - Cell typography

    /// Visual hierarchy role for a table text column.
    enum TextColumnRole {
        case primary
        case secondary
        case numeric
        case rating
        case muted
    }

    /// Returns a copy of `baseFont` using monospaced (tabular) digits while
    /// preserving the Dynamic Type scale.
    static func tabularFont(from baseFont: NSFont) -> NSFont {
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .featureSettings: [
                [
                    NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                    NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
                ],
            ],
        ])
        return NSFont(descriptor: descriptor, size: 0) ?? baseFont
    }

    /// Applies role-based colour, weight, tabular digits, and alignment to a
    /// table text field.
    static func styleTextCell(
        _ cell: NSTableCellView?,
        baseFont: NSFont,
        role: TextColumnRole,
        alignment: NSTextAlignment = .left,
        isNowPlaying: Bool = false
    ) {
        guard let cell, let field = cell.textField else { return }
        field.alignment = alignment

        switch role {
        case .numeric:
            let tabular = Self.tabularFont(from: baseFont)
            field.font = isNowPlaying
                ? NSFontManager.shared.convert(tabular, toHaveTrait: .boldFontMask)
                : tabular

        case .primary:
            field.font = isNowPlaying
                ? NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
                : baseFont

        case .secondary, .rating, .muted:
            field.font = baseFont
        }

        let normalColor: NSColor
        let emphasizedColor: NSColor?
        switch role {
        case .muted:
            normalColor = .tertiaryLabelColor
            emphasizedColor = nil

        case .rating:
            normalColor = NSColor(Color.ratingFill)
            emphasizedColor = nil

        case .primary:
            normalColor = isNowPlaying ? .controlAccentColor : .labelColor
            emphasizedColor = isNowPlaying ? .alternateSelectedControlTextColor : nil

        case .secondary, .numeric:
            normalColor = isNowPlaying ? .labelColor : .secondaryLabelColor
            emphasizedColor = nil
        }
        if let textCell = cell as? TableTextCellView {
            textCell.apply(normalColor: normalColor, emphasizedColor: emphasizedColor)
        } else {
            field.textColor = normalColor
        }
    }
}

// MARK: - GlassTableRowView

/// Rounded inset row view with subtle striping, hover feedback, and a soft
/// accent pill for the now-playing track.
@MainActor
final class GlassTableRowView: NSTableRowView {
    var isNowPlaying = false {
        didSet {
            if oldValue != self.isNowPlaying {
                self.needsDisplay = true
            }
        }
    }

    var isAlternateRow = false {
        didSet {
            if oldValue != self.isAlternateRow {
                self.needsDisplay = true
            }
        }
    }

    private var isHovered = false {
        didSet {
            if oldValue != self.isHovered {
                self.needsDisplay = true
            }
        }
    }

    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = self.hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        self.isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        self.isHovered = false
    }

    override func prepareForReuse() {
        self.isNowPlaying = false
        self.isAlternateRow = false
        self.isHovered = false
        super.prepareForReuse()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard !self.isSelected else { return }
        let rect = self.bounds.insetBy(dx: 6, dy: 1)
        guard rect.width > 0, rect.height > 0 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if self.isNowPlaying {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            path.fill()
        } else if self.isHovered {
            NSColor.labelColor.withAlphaComponent(0.055).setFill()
            path.fill()
        } else if self.isAlternateRow {
            let highContrastNames: [NSAppearance.Name] = [
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastVibrantLight,
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastVibrantDark,
            ]
            let alpha: CGFloat = highContrastNames.contains(self.effectiveAppearance.name) ? 0.05 : 0.025
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            path.fill()
        }
    }

    override func drawSeparator(in dirtyRect: NSRect) {
        // No horizontal grid lines between rounded inset rows.
    }
}

// MARK: - GlassTableHeaderView

/// Hit-test-transparent visual effect view used as the frosted backdrop for
/// `GlassTableHeaderView` so column clicks, resizes, and drags pass through.
@MainActor
private final class PassthroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Hit-test-transparent overlay drawing column titles, sort indicators, and
/// the bottom hairline above the frosted `GlassTableHeaderView` backdrop.
@MainActor
private final class GlassTableHeaderOverlayView: NSView {
    weak var headerView: GlassTableHeaderView?

    override var isFlipped: Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            NSColor.windowBackgroundColor.setFill()
            dirtyRect.fill()
        } else {
            NSColor.clear.setFill()
            dirtyRect.fill()
        }

        guard let headerView = self.headerView,
              let tableView = headerView.tableView else { return }
        let sortDescriptors = tableView.sortDescriptors

        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let colRect = headerView.headerRect(ofColumn: index)
            guard colRect.intersects(dirtyRect) else { continue }
            column.headerCell.draw(withFrame: colRect, in: headerView)
            if let key = column.sortDescriptorPrototype?.key,
               let matchIndex = sortDescriptors.firstIndex(where: { $0.key == key }) {
                let indicatorRect = column.headerCell.sortIndicatorRect(forBounds: colRect)
                column.headerCell.drawSortIndicator(
                    withFrame: indicatorRect,
                    in: headerView,
                    ascending: sortDescriptors[matchIndex].ascending,
                    priority: matchIndex
                )
            }
        }

        let hairline = NSRect(
            x: self.bounds.minX + 8,
            y: self.bounds.maxY - 1,
            width: max(0, self.bounds.width - 16),
            height: 1
        )
        if hairline.intersects(dirtyRect) {
            NSColor.separatorColor.withAlphaComponent(0.28).setFill()
            hairline.fill()
        }
    }
}

/// Frosted translucent header view without legacy vertical pipe dividers,
/// preventing scrolled table rows from overlapping column headings.
@MainActor
final class GlassTableHeaderView: NSTableHeaderView {
    private let backdropView = PassthroughVisualEffectView()
    private let contentOverlay = GlassTableHeaderOverlayView()

    override var needsDisplay: Bool {
        didSet {
            if self.needsDisplay {
                self.contentOverlay.needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("unavailable")
    }

    private func setupLayers() {
        self.wantsLayer = true

        self.backdropView.frame = self.bounds
        self.backdropView.autoresizingMask = [.width, .height]
        self.backdropView.material = .windowBackground
        self.backdropView.blendingMode = .withinWindow
        self.backdropView.state = .followsWindowActiveState
        self.addSubview(self.backdropView)

        self.contentOverlay.headerView = self
        self.contentOverlay.frame = self.bounds
        self.contentOverlay.autoresizingMask = [.width, .height]
        self.addSubview(self.contentOverlay)
        self.syncTransparencyState()
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        self.contentOverlay.needsDisplay = true
    }

    override func layout() {
        super.layout()
        self.backdropView.frame = self.bounds
        self.contentOverlay.frame = self.bounds
        self.syncTransparencyState()
        self.contentOverlay.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.syncTransparencyState()
        self.contentOverlay.needsDisplay = true
    }

    private func syncTransparencyState() {
        self.backdropView.isHidden = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    override func draw(_ dirtyRect: NSRect) {
        if self.draggedColumn >= 0 {
            self.contentOverlay.isHidden = true
            super.draw(dirtyRect)
            return
        }
        self.contentOverlay.isHidden = false
    }
}

// MARK: - GlassTableHeaderCell

/// Translucent header cell rendering secondary semibold labels without opaque
/// bezels or vertical dividers.
@MainActor
final class GlassTableHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        self.drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let baseFont = NSFont.preferredFont(forTextStyle: .footnote)
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.semibold],
        ])
        let font = NSFont(descriptor: descriptor, size: 0) ?? baseFont

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = self.alignment
        paragraph.lineBreakMode = .byTruncatingTail

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]

        var trailingInset: CGFloat = 6
        if let headerView = controlView as? NSTableHeaderView,
           let tableView = headerView.tableView,
           let column = tableView.tableColumns.first(where: { $0.headerCell === self }),
           let key = column.sortDescriptorPrototype?.key,
           tableView.sortDescriptors.contains(where: { $0.key == key }) {
            trailingInset = 18
        }

        let textRect = NSRect(
            x: cellFrame.minX + 6,
            y: cellFrame.minY,
            width: max(0, cellFrame.width - 6 - trailingInset),
            height: cellFrame.height
        )
        let attributed = NSAttributedString(string: self.stringValue, attributes: attributes)
        let size = attributed.size()
        let drawRect = NSRect(
            x: textRect.minX,
            y: textRect.minY + (textRect.height - size.height) / 2,
            width: textRect.width,
            height: size.height
        )
        attributed.draw(in: drawRect)
    }
}
