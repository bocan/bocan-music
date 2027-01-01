import Foundation
import Observability

/// Walks a directory tree and emits audio file URLs.
///
/// Skips:
/// - Hidden files and directories (names starting with `.`)
/// - Package bundles (`.app`, `.bundle`, etc.)
/// - Broken symlinks
/// - iCloud placeholder files (`.icloud` suffix), unless `iCloudDownload`
///   is `true` in which case a download is requested before the file is
///   skipped (it will be picked up on the next scan when materialised).
/// - Files with unsupported extensions
public enum FileWalker {
    /// Returns an `AsyncStream` of audio file URLs under `rootURL`.
    ///
    /// The stream completes when the directory has been fully enumerated.
    ///
    /// - Parameters:
    ///   - rootURL: Directory or single file to walk.
    ///   - supportedExtensions: Lower-case file extensions to emit.
    ///   - iCloudDownload: When `true`, request download of any iCloud
    ///     placeholders encountered. ADR-004 audit H7.
    /// Pull-based directory traversal cursor using O(directory depth) memory
    /// (~4 KiB) instead of pushing all 100k+ URLs + prefetched resource caches
    /// into an unbounded `AsyncStream` buffer (~50–70 MB).
    private final class DirectoryCursor: @unchecked Sendable {
        private static let resourceKeys: [URLResourceKey] = [
            .isDirectoryKey,
            .isHiddenKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .fileSizeKey,
            // Prefetched so ScanCoordinator.prepareOne can read size + mtime
            // straight from the URL cache instead of a second stat(2). #278.
            .contentModificationDateKey,
        ]

        private let rootURL: URL
        private var didStart = false
        private var stack: [FileManager.DirectoryEnumerator] = []
        private var singleFile: URL?
        private let supportedExtensions: Set<String>
        private let iCloudDownload: Bool

        init(rootURL: URL, supportedExtensions: Set<String>, iCloudDownload: Bool) {
            self.rootURL = rootURL
            self.supportedExtensions = supportedExtensions
            self.iCloudDownload = iCloudDownload
        }

        private func startIfNeeded() {
            guard !self.didStart else { return }
            self.didStart = true
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: self.rootURL.path, isDirectory: &isDir) else { return }
            if !isDir.boolValue {
                if self.supportedExtensions.contains(self.rootURL.pathExtension.lowercased()) {
                    self.singleFile = self.rootURL
                }
                return
            }
            if let enumerator = fm.enumerator(
                at: self.rootURL,
                includingPropertiesForKeys: Self.resourceKeys,
                options: [.skipsSubdirectoryDescendants]
            ) {
                self.stack.append(enumerator)
            }
        }

        func nextURL() -> URL? {
            if Task.isCancelled {
                self.stack.removeAll(keepingCapacity: false)
                return nil
            }
            self.startIfNeeded()
            if let single = self.singleFile {
                self.singleFile = nil
                return single
            }
            while !self.stack.isEmpty {
                if Task.isCancelled {
                    self.stack.removeAll(keepingCapacity: false)
                    return nil
                }
                let current = self.stack[self.stack.count - 1]
                guard let item = current.nextObject() else {
                    self.stack.removeLast()
                    continue
                }
                guard let child = item as? URL else {
                    continue
                }
                if let matched = self.inspect(child) {
                    return matched
                }
            }
            return nil
        }

        private func inspect(_ child: URL) -> URL? {
            let name = child.lastPathComponent
            if name.hasSuffix(".icloud") {
                if self.iCloudDownload {
                    FileWalker.requestICloudDownload(ofPlaceholder: child, named: name)
                }
                return nil
            }
            if name.hasPrefix(".") {
                return nil
            }
            let resourceValues = try? child.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey]
            )
            if resourceValues?.isHidden == true {
                return nil
            }
            if resourceValues?.isSymbolicLink == true {
                let target = child.resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: target.path) else { return nil }
            }
            if resourceValues?.isDirectory == true {
                if resourceValues?.isPackage == true {
                    return nil
                }
                if let sub = FileManager.default.enumerator(
                    at: child,
                    includingPropertiesForKeys: Self.resourceKeys,
                    options: [.skipsSubdirectoryDescendants]
                ) {
                    self.stack.append(sub)
                }
                return nil
            }
            return self.supportedExtensions.contains(child.pathExtension.lowercased()) ? child : nil
        }
    }

    /// Lazily streams supported audio file URLs under `rootURL`.
    public static func walk(
        _ rootURL: URL,
        supportedExtensions: Set<String>,
        iCloudDownload: Bool = false
    ) -> AsyncStream<URL> {
        let cursor = DirectoryCursor(
            rootURL: rootURL,
            supportedExtensions: supportedExtensions,
            iCloudDownload: iCloudDownload
        )
        return AsyncStream {
            guard !Task.isCancelled else { return nil }
            return cursor.nextURL()
        }
    }

    // MARK: - Private

    private static let log = AppLogger.make(.library)

    private static func enumerate(
        _ url: URL,
        extensions supportedExtensions: Set<String>,
        iCloudDownload: Bool,
        yield: (URL) -> Void
    ) {
        // Cooperative cancellation: the owning scan can be cancelled mid-walk
        // (app backgrounded, library re-pointed). Bail before doing more work.
        if Task.isCancelled {
            return
        }

        let fm = FileManager.default

        // If the root itself is a supported audio file, yield it directly.
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists else { return }

        if !isDir.boolValue {
            let ext = url.pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                yield(url)
            }
            return
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isHiddenKey,
                .isSymbolicLinkKey,
                .isPackageKey,
                .fileSizeKey,
                // Prefetched so ScanCoordinator.importOne can read size + mtime
                // straight from the URL cache instead of a second stat(2). #278.
                .contentModificationDateKey,
            ],
            options: [.skipsSubdirectoryDescendants]
        ) else { return }

        for case let child as URL in enumerator {
            // Cooperative cancellation inside the per-child loop: a single
            // directory can hold thousands of entries, so check every iteration.
            if Task.isCancelled {
                return
            }

            self.visit(child, extensions: supportedExtensions, iCloudDownload: iCloudDownload, yield: yield)
        }
    }

    /// Handles one entry of a directory: skips it, recurses into it, or
    /// yields it when it is a supported audio file.
    private static func visit(
        _ child: URL,
        extensions supportedExtensions: Set<String>,
        iCloudDownload: Bool,
        yield: (URL) -> Void
    ) {
        let name = child.lastPathComponent
        // Skip hidden
        if name.hasPrefix(".") {
            return
        }
        // iCloud placeholder: optionally request download, then skip.
        if name.hasSuffix(".icloud") {
            if iCloudDownload {
                self.requestICloudDownload(ofPlaceholder: child, named: name)
            }
            return
        }

        let resourceValues = try? child.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey]
        )
        let isDirectory = resourceValues?.isDirectory ?? false
        let isPackage = resourceValues?.isPackage ?? false
        let isSymlink = resourceValues?.isSymbolicLink ?? false
        let isHidden = resourceValues?.isHidden ?? false

        if isHidden {
            return
        }

        // Skip broken symlinks (resolve to target; skip if target doesn't exist)
        if isSymlink {
            let target = child.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: target.path) else { return }
        }

        if isDirectory {
            if isPackage {
                return
            } // skip .app etc.
            // Recurse
            self.enumerate(
                child,
                extensions: supportedExtensions,
                iCloudDownload: iCloudDownload,
                yield: yield
            )
            return
        }

        // File: check extension
        let ext = child.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return }
        yield(child)
    }

    /// Asks iCloud to download the file behind the placeholder `child`.
    private static func requestICloudDownload(ofPlaceholder child: URL, named name: String) {
        let fm = FileManager.default
        // The placeholder name is `.<original>.icloud`; the real
        // URL is the same parent + the original name.
        let realName = String(name.dropFirst().dropLast(".icloud".count))
        let realURL = child.deletingLastPathComponent().appendingPathComponent(realName)
        do {
            try fm.startDownloadingUbiquitousItem(at: realURL)
            self.log.debug("walker.icloud.download_requested", ["path": realURL.path])
        } catch {
            self.log.warning("walker.icloud.download_failed", [
                "path": realURL.path,
                "error": String(reflecting: error),
            ])
        }
    }

    /// Test hook: runs the recursive enumeration synchronously in the current
    /// task context (no detached task) and returns the URLs it yields. Lets the
    /// cancellation regression test observe `enumerate`'s cooperative bail
    /// directly, without the `AsyncStream` consumer's own cancellation masking
    /// it. See #265.
    static func collectForTesting(_ url: URL, extensions: Set<String>) -> [URL] {
        var out: [URL] = []
        self.enumerate(url, extensions: extensions, iCloudDownload: false) { out.append($0) }
        return out
    }
}
