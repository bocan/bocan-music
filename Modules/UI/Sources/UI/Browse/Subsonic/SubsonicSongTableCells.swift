import AppKit
import ImageIO
import Foundation
import Subsonic

// MARK: - Subsonic cover art

extension CoverArtTableCell {
    /// Loads a Subsonic entity's cover for the shared cover art cell (#695):
    /// resolves the URL through `SubsonicCoverArtProvider`, then loads the
    /// image through the shared cache. Nil without a provider or an entity.
    static func subsonicLoad(
        provider: SubsonicCoverArtProvider?,
        serverID: UUID,
        entityID: String?
    ) -> Load? {
        guard let provider, let entityID else { return nil }
        return {
            guard let url = try? await provider.coverArtURL(
                serverID: serverID,
                entityID: entityID,
                size: 64
            ) else { return nil }
            guard !Task.isCancelled else { return nil }
            return await SubsonicImageCache.shared.image(url: url)
        }
    }
}

// MARK: - SubsonicStarButtonCell

/// `NSTableCellView` for the star (★) column.
///
/// Manages its own optimistic visual state so taps feel instant, without
/// needing a full SwiftUI re-render cycle.
final class SubsonicStarButtonCell: NSTableCellView {
    private static let starredColor = NSColor.systemYellow
    private static let unstarredColor = NSColor.tertiaryLabelColor

    private let button = NSButton(frame: .zero)
    private var songID: String?
    private var isStarred = false
    private var onToggle: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sStarCell")
        self.button.translatesAutoresizingMaskIntoConstraints = false
        self.button.isBordered = false
        self.button.bezelStyle = .inline
        self.button.target = self
        self.button.action = #selector(self.tapped)
        addSubview(self.button)
        NSLayoutConstraint.activate([
            self.button.centerXAnchor.constraint(equalTo: centerXAnchor),
            self.button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("unavailable")
    }

    func configure(starred: Bool, action: @escaping (String) -> Void, songID: String) {
        self.songID = songID
        self.isStarred = starred
        self.onToggle = action
        self.updateButton()
    }

    private func updateButton() {
        let bodyFont = NSFont.preferredFont(forTextStyle: .body)
        let color: NSColor = self.isStarred ? Self.starredColor : Self.unstarredColor
        let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: color]
        self.button.attributedTitle = NSAttributedString(string: "\u{2605}", attributes: attrs)
        self.button.setAccessibilityLabel(self.isStarred ? L10n.string("Starred") : L10n.string("Not starred"))
        self.button.toolTip = self.isStarred ? L10n.string("Starred — click to unstar") : L10n.string("Click to star")
    }

    @objc private func tapped() {
        guard let id = songID else { return }
        self.isStarred.toggle()
        self.updateButton()
        self.onToggle?(id)
    }
}

// MARK: - SubsonicImageCache

/// Thread-safe NSImage cache for Subsonic/Jellyfin cover art table thumbnails.
///
/// Downsamples downloaded images at decode time via `CGImageSource` (max 128px)
/// and enforces an explicit decoded-byte `totalCostLimit` so a server ignoring
/// `size=64` cannot inflate RAM to gigabytes.
actor SubsonicImageCache {
    static let shared = SubsonicImageCache()

    private static let maxThumbnailPixels = 128

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        // 16 MB ceiling (300 × 128×128×4 = ~19.6 MB max)
        c.totalCostLimit = 16 * 1024 * 1024
        return c
    }()

    /// Returns a downsampled decoded `NSImage` for `url`, downloading it if not cached.
    func image(url: URL) async -> NSImage? {
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let (data, _) = try? await self.session.data(from: url),
              let cg = Self.downsampledCGImage(from: data, maxPixels: Self.maxThumbnailPixels) else {
            return nil
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        self.cache.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }

    private static func downsampledCGImage(from data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
