import Foundation

// MARK: - CoverArtFiles

/// Where a cover's full-size image lives on disk.
///
/// Working art is capped at 4096 px on its longest side. A larger cover keeps
/// its full-size bytes in `originals/`, beside the two-character working
/// folders, under the same file name (ADR-010 "Show original", #583).
public enum CoverArtFiles {
    /// The full-size image for the working art at `workingPath`: the kept
    /// original when there is one, otherwise the working file itself (which
    /// is then the full image, or the best copy left after an original was
    /// evicted), or `nil` when neither exists on disk.
    public static func fullSizeURL(forWorkingPath workingPath: String) -> URL? {
        let working = URL(fileURLWithPath: workingPath)
        let original = self.originalURL(forWorking: working)
        let fm = FileManager.default
        if fm.fileExists(atPath: original.path) {
            return original
        }
        return fm.fileExists(atPath: working.path) ? working : nil
    }

    /// `<cacheRoot>/originals/<hash>.<ext>` for working art at
    /// `<cacheRoot>/<hash[0..<2]>/<hash>.<ext>`. The single place that knows
    /// the layout, shared by the writer (`CoverArtCache.persist`) and readers.
    static func originalURL(forWorking working: URL) -> URL {
        working.deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("originals", isDirectory: true)
            .appendingPathComponent(working.lastPathComponent)
    }
}
