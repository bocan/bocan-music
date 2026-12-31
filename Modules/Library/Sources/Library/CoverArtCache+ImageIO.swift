import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - CoverArtCache ImageIO helpers

extension CoverArtCache {
    struct DownsampleResult {
        let data: Data
        let didDownsample: Bool
        let pixelSize: CGSize?
    }

    /// Reads image pixel dimensions without decoding or re-encoding the image.
    func imagePixelSize(data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return self.pixelSize(of: source)
    }

    /// Reads image pixel dimensions from a file without decoding its pixels.
    func imagePixelSize(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return self.pixelSize(of: source)
    }

    private func pixelSize(of source: CGImageSource) -> CGSize? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, opts as CFDictionary) as? [CFString: Any],
              let widthNum = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNum = props[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        return CGSize(width: widthNum.intValue, height: heightNum.intValue)
    }

    /// Returns a downsampled copy when the longest side exceeds `maxLongestSide`,
    /// otherwise returns the original data unchanged. The pixel size is
    /// reported so the DB row can store it.
    func downsampleIfNeeded(data: Data, fileExtension: String) -> DownsampleResult {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return DownsampleResult(data: data, didDownsample: false, pixelSize: nil)
        }
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, opts as CFDictionary) as? [CFString: Any],
              let widthNum = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNum = props[kCGImagePropertyPixelHeight] as? NSNumber else {
            return DownsampleResult(data: data, didDownsample: false, pixelSize: nil)
        }
        let width = widthNum.intValue
        let height = heightNum.intValue
        let longest = max(width, height)
        guard longest > self.maxLongestSide else {
            return DownsampleResult(
                data: data,
                didDownsample: false,
                pixelSize: CGSize(width: width, height: height)
            )
        }

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: self.maxLongestSide,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary),
              let outData = self.encode(thumb, fileExtension: fileExtension) else {
            return DownsampleResult(
                data: data,
                didDownsample: false,
                pixelSize: CGSize(width: width, height: height)
            )
        }
        return DownsampleResult(
            data: outData as Data,
            didDownsample: true,
            pixelSize: CGSize(width: thumb.width, height: thumb.height)
        )
    }

    /// Encodes `thumb` as PNG (for a `png` extension) or JPEG, or returns
    /// `nil` when the image destination cannot be made or finalized.
    private func encode(_ thumb: CGImage, fileExtension: String) -> NSMutableData? {
        let utType: CFString = (fileExtension == "png")
            ? UTType.png.identifier as CFString
            : UTType.jpeg.identifier as CFString
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData as CFMutableData, utType, 1, nil) else {
            return nil
        }
        let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(dest, thumb, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return outData
    }
}
