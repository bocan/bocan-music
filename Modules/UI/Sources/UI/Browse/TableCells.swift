import AppKit

// MARK: - TableCells

/// The text cell and the cover art cell that the four song tables share:
/// the local songs table, History, Subsonic and Jellyfin (#695). Each table
/// keeps its own reuse identifiers, so a cell is never reused across tables.
@MainActor
enum TableCells {
    /// A reused text cell for `identifier`, or a new one: a single-line label
    /// inset 4 pt on each side, centred vertically, truncated at the tail.
    static func text(
        _ identifier: NSUserInterfaceItemIdentifier,
        in tableView: NSTableView,
        truncatesLastVisibleLine: Bool = false
    ) -> TableTextCellView {
        if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? TableTextCellView {
            return reused
        }
        let cell = TableTextCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        if truncatesLastVisibleLine {
            field.cell?.truncatesLastVisibleLine = true
        }
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// A reused cover art cell for `identifier`, or a new one.
    static func coverArt(_ identifier: NSUserInterfaceItemIdentifier, in tableView: NSTableView) -> CoverArtTableCell {
        tableView.makeView(withIdentifier: identifier, owner: nil) as? CoverArtTableCell
            ?? CoverArtTableCell(identifier: identifier)
    }
}

// MARK: - TableTextCellView

/// Text cell that can use one colour on a normal row and another on an
/// emphasized (selected) row. AppKit changes `backgroundStyle` when the row
/// selection changes, so the now-playing title can stay accent-coloured on an
/// unselected row and switch to the selected-row text colour on a blue row.
@MainActor
final class TableTextCellView: NSTableCellView {
    private var normalTextColor: NSColor = .labelColor
    private var emphasizedTextColor: NSColor?

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            self.applyTextColor()
        }
    }

    func apply(normalColor: NSColor, emphasizedColor: NSColor? = nil) {
        self.normalTextColor = normalColor
        self.emphasizedTextColor = emphasizedColor
        self.applyTextColor()
    }

    private func applyTextColor() {
        guard let field = self.textField else { return }
        if self.backgroundStyle == .emphasized, let emphasized = self.emphasizedTextColor {
            field.textColor = emphasized
        } else {
            field.textColor = self.normalTextColor
        }
    }
}

// MARK: - CoverArtTableCell

/// `NSTableCellView` for a cover art column.
///
/// The image sits in a square with rounded corners that fills the row height,
/// less 2 pt above and below, centred horizontally. Each table supplies the
/// load, so the cell knows nothing about where the image comes from. A new
/// `configure` cancels the load in flight, so a reused cell never shows the
/// previous row's cover.
final class CoverArtTableCell: NSTableCellView {
    /// Loads the image for one row. Runs in a task the cell cancels on reuse.
    typealias Load = @MainActor @Sendable () async -> NSImage?

    private let imageContainer = NSView()
    private let placeholderImageView = NSImageView()
    private let artImageView = NSImageView()
    private var loadTask: Task<Void, Never>?
    private var currentArtKey: String?

    /// The image the cell shows now; nil while a load runs or without art.
    var shownImage: NSImage? {
        self.artImageView.image
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        // The container fills the cell and clips the image.
        self.imageContainer.translatesAutoresizingMaskIntoConstraints = false
        self.imageContainer.wantsLayer = true
        self.imageContainer.layer?.cornerRadius = 5
        self.imageContainer.layer?.cornerCurve = .continuous
        self.imageContainer.layer?.masksToBounds = true
        self.imageContainer.layer?.borderWidth = 0.5
        addSubview(self.imageContainer)

        self.placeholderImageView.translatesAutoresizingMaskIntoConstraints = false
        self.placeholderImageView.image = NSImage(
            systemSymbolName: "music.note",
            accessibilityDescription: nil
        )
        self.placeholderImageView.contentTintColor = .tertiaryLabelColor
        self.placeholderImageView.imageScaling = .scaleProportionallyDown
        self.placeholderImageView.symbolConfiguration = NSImage.SymbolConfiguration(scale: .small)
        self.imageContainer.addSubview(self.placeholderImageView)

        self.artImageView.translatesAutoresizingMaskIntoConstraints = false
        self.artImageView.imageScaling = .scaleProportionallyUpOrDown
        self.artImageView.imageAlignment = .alignCenter
        self.artImageView.animates = false
        self.imageContainer.addSubview(self.artImageView)

        NSLayoutConstraint.activate([
            self.imageContainer.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            self.imageContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            self.imageContainer.widthAnchor.constraint(equalTo: self.imageContainer.heightAnchor),
            self.imageContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            self.placeholderImageView.centerXAnchor.constraint(equalTo: self.imageContainer.centerXAnchor),
            self.placeholderImageView.centerYAnchor.constraint(equalTo: self.imageContainer.centerYAnchor),
            self.placeholderImageView.widthAnchor.constraint(equalTo: self.imageContainer.widthAnchor, multiplier: 0.55),
            self.placeholderImageView.heightAnchor.constraint(equalTo: self.imageContainer.heightAnchor, multiplier: 0.55),
            self.artImageView.leadingAnchor.constraint(equalTo: self.imageContainer.leadingAnchor),
            self.artImageView.trailingAnchor.constraint(equalTo: self.imageContainer.trailingAnchor),
            self.artImageView.topAnchor.constraint(equalTo: self.imageContainer.topAnchor),
            self.artImageView.bottomAnchor.constraint(equalTo: self.imageContainer.bottomAnchor),
        ])
        self.updateContainerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.updateContainerColors()
    }

    private func updateContainerColors() {
        self.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.imageContainer.layer?.backgroundColor = NSColor.quaternaryLabelColor
                .withAlphaComponent(0.28)
                .cgColor
            self.imageContainer.layer?.borderColor = NSColor.labelColor
                .withAlphaComponent(0.12)
                .cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("unavailable")
    }

    /// Clears the cell (unless already showing the same `artKey` or given a
    /// `cachedImage`), sets its VoiceOver label, and starts `load` if given.
    ///
    /// - Parameters:
    ///   - title: the row's title, spoken as "<title> artwork".
    ///   - hasArt: whether the row names a cover. It decides the label, even
    ///     when there is no `load` to fetch the cover with.
    ///   - artKey: stable identifier for the cover currently being displayed.
    ///     When a row is reloaded for a non-art change (such as the now-playing
    ///     highlight or a play-count bump), matching `artKey` preserves the
    ///     already-rendered image without flashing the placeholder.
    ///   - cachedImage: synchronously fetched in-memory image, if available.
    ///   - load: fetches the image; nil leaves the cell empty (unless satisfied
    ///     by `cachedImage` or a matching `artKey`).
    func configure(
        title: String,
        hasArt: Bool,
        artKey: String? = nil,
        cachedImage: NSImage? = nil,
        load: Load? = nil
    ) {
        self.loadTask?.cancel()
        self.loadTask = nil
        setAccessibilityLabel(hasArt ? L10n.string("\(title) artwork") : L10n.string("No artwork"))
        if hasArt, let cachedImage {
            self.currentArtKey = artKey
            self.artImageView.image = cachedImage
            self.placeholderImageView.isHidden = true
            return
        }
        if hasArt, let artKey, artKey == self.currentArtKey, self.artImageView.image != nil {
            self.placeholderImageView.isHidden = true
            return
        }
        self.currentArtKey = artKey
        self.artImageView.image = nil
        self.placeholderImageView.isHidden = false
        guard let load else { return }
        self.loadTask = Task { @MainActor [weak self] in
            let image = await load()
            guard !Task.isCancelled, let self, self.currentArtKey == artKey else { return }
            self.artImageView.image = image
            self.placeholderImageView.isHidden = image != nil
        }
    }
}
