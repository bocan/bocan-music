import Foundation
import Observability
import Persistence

// MARK: - ScanCoordinator seeding

extension ScanCoordinator {
    private struct ParentRange {
        let start: Int
        let end: Int
    }

    private enum ParentMatch {
        case inside
        case checkFile(canonicalParent: String)
        case outside
    }

    private struct SeedCache {
        let rootPaths: [String]
        let rootPathSet: Set<String>
        let rootAliasSet: Set<String>
        let rootParentDirs: Set<String>
        var parentCache: [String: ParentMatch] = [:]
        var lastParentBytes: [UInt8] = []
        var lastParentMatch: ParentMatch = .outside

        init(rootPaths: [String], rootAliases: [String]) {
            self.rootPaths = rootPaths
            self.rootPathSet = Set(rootPaths)
            self.rootAliasSet = Set(rootAliases)
            self.rootParentDirs = Set((rootPaths + rootAliases).compactMap { root in
                guard let slash = root.lastIndex(of: "/"), slash != root.startIndex else { return nil }
                return String(root[..<slash])
            })
            self.parentCache.reserveCapacity(512)
            self.lastParentBytes.reserveCapacity(128)
        }

        mutating func isInside(urlString urlStr: String) -> Bool? {
            if urlStr.hasPrefix("file:///"), !urlStr.utf8.contains(0x25) {
                return self.isInsidePlainFileURL(urlStr)
            }
            return self.isInsideFallbackURL(urlStr)
        }

        private mutating func isInsidePlainFileURL(_ urlStr: String) -> Bool? {
            guard let range = Self.findParentRange(urlStr) else {
                return self.isInsideFallbackURL(urlStr)
            }
            let match = self.matchForParent(urlStr, range: range)
            switch match {
            case .inside:
                return true

            case .outside:
                return false

            case let .checkFile(canonicalParent):
                let fileName = Self.sliceUTF8(urlStr, start: range.end + 1)
                let trackPath = canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
                return self.rootPathSet.contains(trackPath) || self.rootAliasSet.contains(trackPath)
            }
        }

        private mutating func matchForParent(_ urlStr: String, range: ParentRange) -> ParentMatch {
            let parentLen = range.end - range.start
            if self.matchesLastParent(urlStr, start: range.start, length: parentLen) {
                return self.lastParentMatch
            }
            let parentStr = Self.sliceUTF8(urlStr, start: range.start, length: parentLen)
            let match: ParentMatch
            if let cached = self.parentCache[parentStr] {
                match = cached
            } else {
                match = self.classifyParent(parentStr)
                self.parentCache[parentStr] = match
            }
            self.updateLastParent(urlStr, start: range.start, length: parentLen, match: match)
            return match
        }

        private func classifyParent(_ parentStr: String) -> ParentMatch {
            let canonicalParent = ScanCoordinator.canonicalPath(parentStr) ?? parentStr
            if self.rootPaths.contains(where: {
                $0 == canonicalParent || LibraryRoot.directory($0, contains: canonicalParent)
            }) {
                return .inside
            }
            if self.rootParentDirs.contains(canonicalParent) {
                return .checkFile(canonicalParent: canonicalParent)
            }
            return .outside
        }

        private func matchesLastParent(_ urlStr: String, start: Int, length: Int) -> Bool {
            guard length == self.lastParentBytes.count else { return false }
            return urlStr.utf8.withContiguousStorageIfAvailable { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return self.lastParentBytes.withUnsafeBufferPointer { lp in
                    guard let lpBase = lp.baseAddress else { return false }
                    return memcmp(base + start, lpBase, length) == 0
                }
            } ?? false
        }

        private mutating func updateLastParent(_ urlStr: String, start: Int, length: Int, match: ParentMatch) {
            self.lastParentBytes.removeAll(keepingCapacity: true)
            urlStr.utf8.withContiguousStorageIfAvailable { buf in
                guard let base = buf.baseAddress else { return }
                self.lastParentBytes.append(contentsOf: UnsafeBufferPointer(start: base + start, count: length))
            }
            self.lastParentMatch = match
        }

        private func isInsideFallbackURL(_ urlStr: String) -> Bool? {
            guard let rawPath = ScanCoordinator.filePath(fromURLString: urlStr) else { return nil }
            let trackPath: String
            if let slash = rawPath.lastIndex(of: "/"), slash != rawPath.startIndex {
                let parent = String(rawPath[..<slash])
                let fileName = rawPath[rawPath.index(after: slash)...]
                let canonicalParent = ScanCoordinator.canonicalPath(parent) ?? parent
                trackPath = canonicalParent == "/" ? "/\(fileName)" : "\(canonicalParent)/\(fileName)"
            } else {
                trackPath = ScanCoordinator.canonicalPath(rawPath) ?? rawPath
            }
            return self.rootPaths.contains { $0 == trackPath || LibraryRoot.directory($0, contains: trackPath) }
        }

        private static func findParentRange(_ urlStr: String) -> ParentRange? {
            let result = urlStr.utf8.withContiguousStorageIfAvailable { buf -> ParentRange? in
                guard let base = buf.baseAddress else { return nil }
                let start = 7 // index of leading '/' after "file://"
                var slash = buf.count - 1
                while slash > start {
                    if base[slash] == 0x2F {
                        return ParentRange(start: start, end: slash)
                    }
                    slash -= 1
                }
                return nil
            }
            return result.flatMap(\.self)
        }

        private static func sliceUTF8(_ urlStr: String, start: Int, length: Int? = nil) -> String {
            urlStr.utf8.withContiguousStorageIfAvailable { buf -> String in
                guard let base = buf.baseAddress else { return "" }
                let len = length ?? (buf.count - start)
                return String(bytes: UnsafeBufferPointer(start: base + start, count: len), encoding: .utf8) ?? ""
            } ?? ""
        }
    }

    /// Seeds the change detector with the enabled tracks under `roots`.
    ///
    /// Uses a lightweight SQL projection (`fetchEnabledSeedInfo`) and memoizes
    /// parent-directory `realpath(3)` calls so 10,000 tracks in 500 folders
    /// issue ~500 syscalls instead of 10,000.
    ///
    /// - Returns: `false` when the library could not be read; the error and
    ///   the finished events are already emitted and the scan must stop.
    func seedChangeDetector(
        roots: [(url: URL, rootID: Int64)],
        start: ContinuousClock.Instant,
        emit: @Sendable (ScanProgress) -> Void
    ) async -> Bool {
        let seedRows: [TrackRepository.SeedInfo]
        do {
            seedRows = try await self.trackRepo.fetchEnabledSeedInfo()
        } catch {
            self.log.error("scan.seed_failed", ["error": String(reflecting: error)])
            emit(.error(url: nil, error: error))
            emit(.finished(ScanProgress.Summary(
                inserted: 0,
                updated: 0,
                removed: 0,
                skipped: 0,
                errors: 1,
                duration: ContinuousClock.now - start
            )))
            return false
        }

        let rootPaths = roots.compactMap { Self.canonicalPath($0.url.path) }
        let rootAliases = roots.map(\.url.path)
        var cache = SeedCache(rootPaths: rootPaths, rootAliases: rootAliases)
        var knownFiles: [ChangeDetector.KnownFile] = []
        knownFiles.reserveCapacity(seedRows.count)

        for row in seedRows where cache.isInside(urlString: row.fileURL) == true {
            knownFiles.append(ChangeDetector.KnownFile(
                url: row.fileURL,
                mtime: row.fileMtime,
                size: row.fileSize,
                hasTagMap: row.hasTagMap
            ))
        }
        await self.changeDetector.seed(knownFiles)
        return true
    }

    /// Fast path extracting a POSIX path from a `file://` URL string without
    /// constructing `Foundation.URL` for every row.
    static func filePath(fromURLString string: String) -> String? {
        guard string.hasPrefix("file://") else {
            return URL(string: string)?.path
        }
        let rest = string.dropFirst("file://".count)
        guard rest.hasPrefix("/") else {
            return URL(string: string)?.path
        }
        if !rest.utf8.contains(0x25) { // '%'
            return String(rest)
        }
        return String(rest).removingPercentEncoding ?? URL(string: string)?.path
    }

    /// Minting a security-scoped bookmark is an expensive per-file syscall.
    /// Internal for `importAndReport` in `ScanCoordinator+Import.swift`.
    func bookmark(for url: URL, existingTrack: Track?) -> Data? {
        var bookmark = existingTrack?.fileBookmark
        if bookmark == nil {
            do {
                bookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                self.log.warning("scan.bookmark.mintFailed", [
                    "url": url.lastPathComponent,
                    "error": String(reflecting: error),
                ])
            }
        }
        return bookmark
    }

    /// Resolves filesystem symlinks via `realpath(3)`.
    static func canonicalPath(_ path: String) -> String? {
        RootCoverage.canonicalPath(path)
    }

    enum PrepareOutcome: Sendable {
        case ready(PreparedTrack)
        case finished(ImportResult)
    }

    struct WalkState {
        let importer: TrackImporter
        let emit: @Sendable (ScanProgress) -> Void
        var inFlight = 0
        var collected: [ImportResult] = []
        var pending: [PreparedTrack] = []
        var walked = 0
    }
}
