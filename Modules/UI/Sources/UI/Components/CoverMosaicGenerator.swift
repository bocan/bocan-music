import AppKit
import ImageIO

// MARK: - CoverMosaicGenerator

/// Off-main-thread actor that composites up to four album-cover images into a
/// 2×2 mosaic. Shared by the playlist header hero and the collection cards
/// (Artists / Genres / Composers grids).
///
/// Results are cached in a memory-pressure-evictable `NSCache` keyed by paths,
/// version, and `sideLength`. Source tiles are downsampled directly at decode
/// time via `CGImageSource` to the target tile pixel size instead of decoding
/// full-resolution covers (cutting 4×4K decode peaks from ~256 MB to ~100 KB).
actor CoverMosaicGenerator {
    static let shared = CoverMosaicGenerator()

    // MARK: - Cache

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        // ~8 MB ceiling (~100 mosaics at 144×144×4 = 83 KB each), evictable under pressure.
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()

    // MARK: - Public

    /// Returns a square `NSImage` composed from up to four entries in `paths`,
    /// or `nil` if no images can be loaded from disk.
    ///
    /// - Parameters:
    ///   - paths:      Ordered cover-art file paths (duplicates are de-duped; up to 4 used).
    ///   - version:    A cache-version key (a playlist's `updated_at`, or `0` when the paths are content-addressed).
    ///   - sideLength: Pixel side length of the result (default 144 px ≈ 72 pt @2×).
    func mosaic(paths: [String], version: Int64, sideLength: Int = 144) -> NSImage? {
        let uniquePaths = paths.filter { !$0.isEmpty }.uniqued().prefix(4)
        let pathList = Array(uniquePaths)
        guard !pathList.isEmpty else { return nil }

        let key = "\(version)|\(sideLength)|\(pathList.joined(separator: "\0"))" as NSString
        if let cached = self.cache.object(forKey: key) {
            return cached
        }

        // Each quadrant needs at most half the mosaic side length (or full side for 1 cover).
        let tilePixels = max(32, pathList.count > 1 ? (sideLength + 1) / 2 : sideLength)
        let cgImages: [CGImage] = pathList.compactMap { path in
            Self.downsampledTile(at: path, maxPixels: tilePixels)
        }
        guard !cgImages.isEmpty else { return nil }

        guard let result = Self.compose(images: cgImages, sideLength: sideLength) else { return nil }
        self.cache.setObject(result, forKey: key, cost: sideLength * sideLength * 4)
        return result
    }

    private static func downsampledTile(at path: String, maxPixels: Int) -> CGImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(
            url, [kCGImageSourceShouldCache: false] as CFDictionary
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

    // MARK: - Composition

    private static func compose(images: [CGImage], sideLength: Int) -> NSImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: sideLength,
            height: sideLength,
            bitsPerComponent: 8,
            bytesPerRow: sideLength * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // Dark fill so any un-covered pixels look intentional.
        ctx.setFillColor(CGColor(gray: 0.15, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: sideLength, height: sideLength))

        let rects = Self.tileRects(count: images.count, sideLength: sideLength)
        for (cgImage, rect) in zip(images, rects) {
            let drawn = Self.aspectFillCrop(cgImage, to: rect) ?? cgImage
            ctx.draw(drawn, in: rect)
        }

        guard let composited = ctx.makeImage() else { return nil }
        let ptSide = CGFloat(sideLength) / 2
        return NSImage(cgImage: composited, size: NSSize(width: ptSide, height: ptSide))
    }

    /// Returns tile rects in the same coordinate system as `CGContext` (origin bottom-left).
    private static func tileRects(count: Int, sideLength: Int) -> [CGRect] {
        let s = CGFloat(sideLength)
        let half = s / 2
        guard count > 1 else {
            return [CGRect(x: 0, y: 0, width: s, height: s)]
        }
        return [
            CGRect(x: 0, y: half, width: half, height: half),
            CGRect(x: half, y: half, width: half, height: half),
            CGRect(x: 0, y: 0, width: half, height: half),
            CGRect(x: half, y: 0, width: half, height: half),
        ]
    }

    /// Crops `image` so it fills `rect` with aspect-fill (centre crop).
    private static func aspectFillCrop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        let targetAR = rect.width / rect.height
        let srcAR = srcW / srcH
        let cropRect: CGRect
        if srcAR > targetAR {
            let cropW = srcH * targetAR
            cropRect = CGRect(x: (srcW - cropW) / 2, y: 0, width: cropW, height: srcH)
        } else {
            let cropH = srcW / targetAR
            cropRect = CGRect(x: 0, y: (srcH - cropH) / 2, width: srcW, height: cropH)
        }
        return image.cropping(to: cropRect)
    }
}

// MARK: - Sequence+uniqued

private extension Sequence where Element: Hashable {
    /// Returns elements in original order with duplicates removed.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
