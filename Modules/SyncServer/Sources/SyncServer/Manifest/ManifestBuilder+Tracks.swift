import AudioEngine
import Foundation
import Observability
import Persistence

// MARK: - Tracks

extension ManifestBuilder {
    /// A library root with its trailing-slash match prefix precomputed once per build.
    struct PreparedRoot: Sendable {
        let root: LibraryRoot
        let prefix: String
        let prefixUTF8: [UInt8]

        init(_ root: LibraryRoot) {
            self.root = root
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            self.prefix = prefix
            self.prefixUTF8 = Array(prefix.utf8)
        }
    }

    /// What a track row is resolved against: the library roots for `relPath`,
    /// and the artist and album names by id.
    struct TrackLookups {
        let roots: [LibraryRoot]
        let artistName: [Int64: String]
        let albumTitle: [Int64: String]
    }

    /// The file-describing fields of a manifest entry: the source file's, or
    /// the prepared artifact's under a transcode preset (ADR-088).
    struct TrackFile {
        let relPath: String
        let size: Int64
        let sha256: String
        let format: String
    }

    /// A prepared artifact: its ledger row and the preset it was encoded with.
    struct PreparedArtifact {
        let row: SyncTranscode
        let preset: TranscodePreset
    }

    /// Transcode inputs bundled for track-list building.
    struct TranscodeContext {
        let preset: TranscodePreset?
        let ledger: [Int64: SyncTranscode]
    }

    func buildTracks(
        allTracks: [Track],
        profileTrackIds: Set<Int64>,
        lookups: TrackLookups,
        preset: TranscodePreset?,
        ledger: [Int64: SyncTranscode]
    ) -> [ManifestTrack] {
        self.buildTracksWithPaths(
            allTracks: allTracks,
            profileTrackIds: profileTrackIds,
            lookups: lookups,
            preparedRoots: lookups.roots.map(PreparedRoot.init),
            transcode: TranscodeContext(preset: preset, ledger: ledger)
        ).tracks
    }

    func buildTracksWithPaths(
        allTracks: [Track],
        profileTrackIds: Set<Int64>,
        lookups: TrackLookups,
        preparedRoots: [PreparedRoot],
        transcode: TranscodeContext
    ) -> (tracks: [ManifestTrack], filePaths: [String]) {
        var candidates = allTracks.filter { !$0.disabled && $0.id.map(profileTrackIds.contains) == true }
        candidates.sort { ($0.id ?? 0) < ($1.id ?? 0) }

        var result: [ManifestTrack] = []
        result.reserveCapacity(candidates.count)
        var filePaths: [String] = []
        filePaths.reserveCapacity(candidates.count)
        var skipped = 0
        var awaiting = 0
        var pathScratch: [UInt8] = []
        pathScratch.reserveCapacity(256)

        for track in candidates {
            guard let id = track.id, let hash = track.contentHash,
                  let resolved = Self.resolvePath(for: track.fileURL, preparedRoots: preparedRoots, scratch: &pathScratch) else {
                skipped += 1
                continue
            }
            if let preset = transcode.preset, TranscodeCoordinator.needsTranscode(track, preset: preset) {
                // ADR-088 served-bytes rule: describe the artifact, and only once it is prepared.
                guard let row = transcode.ledger[id] else {
                    awaiting += 1
                    continue
                }
                result.append(self.makeArtifactTrack(
                    track,
                    id: id,
                    relPath: resolved.relPath,
                    artifact: PreparedArtifact(row: row, preset: preset),
                    lookups: lookups
                ))
            } else {
                result.append(self.makeTrack(
                    track,
                    id: id,
                    file: TrackFile(relPath: resolved.relPath, size: track.fileSize, sha256: hash, format: track.fileFormat),
                    clip: nil,
                    lookups: lookups
                ))
            }
            filePaths.append(resolved.fullPath)
        }

        if skipped > 0 {
            self.log.debug("manifest.tracks.skipped", ["count": skipped])
        }
        if awaiting > 0 {
            self.log.debug("manifest.tracks.awaiting_transcode", ["count": awaiting])
        }
        return (result, filePaths)
    }

    /// A manifest entry whose file-describing fields are the prepared
    /// artifact's (ADR-088): ledger size and hash, the preset's format and
    /// extension, lossy artifact properties, and `sourceFormat` for display.
    private func makeArtifactTrack(
        _ track: Track,
        id: Int64,
        relPath: String,
        artifact prepared: PreparedArtifact,
        lookups: TrackLookups
    ) -> ManifestTrack {
        let row = prepared.row
        let preset = prepared.preset
        var artifact = self.makeTrack(
            track,
            id: id,
            file: TrackFile(
                relPath: Self.swapExtension(relPath, to: preset.fileExtension),
                size: row.size,
                sha256: row.sha256,
                format: preset.formatName
            ),
            clip: nil,
            lookups: lookups
        )
        artifact.sourceFormat = track.fileFormat
        artifact.bitrate = row.bitrate ?? preset.targetKbps
        artifact.sampleRate = Int(preset.outputSampleRate(forSourceRate: Int32(track.sampleRate ?? 44100)))
        artifact.bitDepth = nil
        artifact.channelCount = track.channelCount.map { min($0, 2) }
        artifact.isLossless = false
        return artifact
    }

    /// The artifact's relPath: the source path with the preset's extension,
    /// so the bytes and the filename agree on the phone.
    /// Matches `NSString.deletingPathExtension + "." + ext`.
    static func swapExtension(_ relPath: String, to ext: String) -> String {
        let utf8 = relPath.utf8
        var lastSlash: String.UTF8View.Index?
        var lastDot: String.UTF8View.Index?
        var i = utf8.startIndex
        while i < utf8.endIndex {
            let b = utf8[i]
            if b == 0x2F /* / */ {
                lastSlash = i
                lastDot = nil
            } else if b == 0x2E /* . */ {
                lastDot = i
            }
            i = utf8.index(after: i)
        }
        let stemEnd: String.UTF8View.Index
        if let dot = lastDot {
            let fileNameStart = lastSlash.map { utf8.index(after: $0) } ?? utf8.startIndex
            // Leading dots (".hidden") and a trailing dot ("foo.") are not
            // extension delimiters in NSString.
            let isLeadingDot = dot == fileNameStart
            let isTrailingDot = utf8.index(after: dot) == utf8.endIndex
            stemEnd = isLeadingDot || isTrailingDot ? utf8.endIndex : dot
        } else {
            stemEnd = utf8.endIndex
        }
        return String(relPath[..<stemEnd]) + "." + ext
    }

    private func makeTrack(
        _ track: Track,
        id: Int64,
        file: TrackFile,
        clip: ManifestClip?,
        lookups: TrackLookups
    ) -> ManifestTrack {
        ManifestTrack(
            id: id,
            relPath: file.relPath,
            size: file.size,
            sha256: file.sha256,
            format: file.format,
            durationMs: Int((track.duration * 1000).rounded()),
            title: track.title,
            artist: track.artistID.flatMap { lookups.artistName[$0] },
            artistId: track.artistID,
            albumArtist: track.albumArtistID.flatMap { lookups.artistName[$0] },
            albumArtistId: track.albumArtistID,
            album: track.albumID.flatMap { lookups.albumTitle[$0] },
            albumId: track.albumID,
            trackNumber: track.trackNumber,
            trackTotal: track.trackTotal,
            discNumber: track.discNumber,
            discTotal: track.discTotal,
            year: track.year,
            genre: track.genre,
            composer: track.composer,
            bpm: track.bpm,
            rating: track.rating,
            loved: track.loved,
            sampleRate: track.sampleRate,
            bitDepth: track.bitDepth,
            bitrate: track.bitrate,
            channelCount: track.channelCount,
            isLossless: track.isLossless,
            sourceFormat: nil,
            replayGain: Self.replayGain(track),
            artworkHash: track.coverArtHash,
            lyricsHash: nil,
            clip: clip
        )
    }

    private static func replayGain(_ track: Track) -> ManifestReplayGain? {
        guard let trackGain = track.replaygainTrackGain else { return nil }
        return ManifestReplayGain(
            trackGain: trackGain,
            trackPeak: track.replaygainTrackPeak,
            albumGain: track.replaygainAlbumGain,
            albumPeak: track.replaygainAlbumPeak
        )
    }

    /// Derives the sanitized relative path of a `file://` URL within a library
    /// root, or `nil` if the track is under no known root or the path is unsafe.
    static func relPath(for fileURL: String, roots: [LibraryRoot]) -> String? {
        var scratch: [UInt8] = []
        return Self.resolvePath(for: fileURL, preparedRoots: roots.map(PreparedRoot.init), scratch: &scratch)?.relPath
    }

    static func relPath(for fileURL: String, preparedRoots: [PreparedRoot]) -> String? {
        var scratch: [UInt8] = []
        return Self.resolvePath(for: fileURL, preparedRoots: preparedRoots, scratch: &scratch)?.relPath
    }

    /// Fast path for standard `file:///` URLs without query/fragment, avoiding
    /// CFURL parsing, reusing a scratch buffer for percent-decoding, matching
    /// root prefixes on raw UTF-8 bytes, and skipping NFC normalization for
    /// pure-ASCII paths. Falls back to `URL(string:)` for any unusual syntax.
    private static func resolvePath(
        for fileURL: String,
        preparedRoots: [PreparedRoot],
        scratch: inout [UInt8]
    ) -> (fullPath: String, relPath: String)? {
        if self.decodeStandardFilePath(fileURL, into: &scratch) {
            return scratch.withUnsafeBufferPointer { buf -> (String, String)? in
                Self.matchPreparedRoot(buf, preparedRoots: preparedRoots)
            }
        }
        return self.resolvePathFallback(fileURL, preparedRoots: preparedRoots)
    }

    private static func matchPreparedRoot(
        _ buf: UnsafeBufferPointer<UInt8>,
        preparedRoots: [PreparedRoot]
    ) -> (fullPath: String, relPath: String)? {
        guard let base = buf.baseAddress else { return nil }
        let count = buf.count
        for prepared in preparedRoots {
            let prefixLen = prepared.prefixUTF8.count
            guard count > prefixLen else { continue }
            let matched = prepared.prefixUTF8.withUnsafeBufferPointer { pbuf -> Bool in
                guard let pbase = pbuf.baseAddress else { return false }
                return memcmp(base, pbase, prefixLen) == 0
            }
            guard matched else { continue }
            // Reject leading '/' (double slash after prefix) and any ".." substring.
            if base[prefixLen] == 0x2F /* / */ {
                return nil
            }
            guard let isASCII = Self.scanRelativeBytes(base + prefixLen, count: count - prefixLen) else {
                return nil
            }
            let relBuf = UnsafeBufferPointer(start: base + prefixLen, count: count - prefixLen)
            guard let rawRelative = String(bytes: relBuf, encoding: .utf8) else { return nil }
            let relative = isASCII ? rawRelative : rawRelative.precomposedStringWithCanonicalMapping
            if !isASCII, relative.isEmpty || relative.hasPrefix("/") || relative.contains("..") {
                return nil
            }
            guard let fullPath = String(bytes: buf, encoding: .utf8) else { return nil }
            return (fullPath, relative)
        }
        return nil
    }

    /// Scans relative-path bytes for non-ASCII characters and rejects `".."`.
    /// Returns `nil` if `".."` is found; otherwise `true` if pure ASCII.
    private static func scanRelativeBytes(_ start: UnsafePointer<UInt8>, count: Int) -> Bool? {
        var isASCII = true
        var prevDot = false
        for i in 0 ..< count {
            let byte = start[i]
            if byte >= 0x80 {
                isASCII = false
            }
            if byte == 0x2E /* . */ {
                if prevDot {
                    return nil
                }
                prevDot = true
            } else {
                prevDot = false
            }
        }
        return isASCII
    }

    private static func resolvePathFallback(
        _ fileURL: String,
        preparedRoots: [PreparedRoot]
    ) -> (fullPath: String, relPath: String)? {
        // Fallback for non-`file:///` or URLs with query/fragment/invalid percent escape.
        guard let url = URL(string: fileURL) else { return nil }
        let path = url.path
        for prepared in preparedRoots {
            let prefix = prepared.prefix
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping
            if relative.isEmpty || relative.hasPrefix("/") || relative.contains("..") {
                return nil
            }
            return (path, relative)
        }
        return nil
    }

    /// Decodes a standard `file:///` URL path (no `?`, `#`, or `;`) directly
    /// into `scratch`, returning `false` if the caller should fall back to `URL(string:)`.
    private static func decodeStandardFilePath(_ fileURL: String, into scratch: inout [UInt8]) -> Bool {
        var copy = fileURL
        return copy.withUTF8 { utf8 in
            let n = utf8.count
            // Minimum prefix: "file:///" (8 bytes). Keep the leading '/' at index 7.
            guard n >= 8,
                  utf8[0] == 0x66, utf8[1] == 0x69, utf8[2] == 0x6C, utf8[3] == 0x65,
                  utf8[4] == 0x3A, utf8[5] == 0x2F, utf8[6] == 0x2F, utf8[7] == 0x2F else {
                return false
            }
            let pathStart = 7
            let pathLen = n - pathStart
            var hasPercent = false
            for i in pathStart ..< n {
                let b = utf8[i]
                if b == 0x25 /* % */ {
                    hasPercent = true
                } else if b == 0x3F /* ? */ || b == 0x23 /* # */ || b == 0x3B /* ; */ {
                    return false
                }
            }
            scratch.removeAll(keepingCapacity: true)
            if !hasPercent {
                if let base = utf8.baseAddress {
                    scratch.append(contentsOf: UnsafeBufferPointer(start: base + pathStart, count: pathLen))
                }
                return true
            }
            scratch.reserveCapacity(pathLen)
            var i = pathStart
            while i < n {
                let b = utf8[i]
                if b == 0x25 /* % */ {
                    guard i + 2 < n,
                          let hi = Self.hexValue(utf8[i + 1]),
                          let lo = Self.hexValue(utf8[i + 2]) else {
                        return false
                    }
                    scratch.append((hi << 4) | lo)
                    i += 3
                } else {
                    scratch.append(b)
                    i += 1
                }
            }
            return true
        }
    }

    @inline(__always)
    private static func hexValue(_ byte: UInt8) -> UInt8? {
        if byte >= 0x30, byte <= 0x39 {
            return byte - 0x30
        }
        if byte >= 0x41, byte <= 0x46 {
            return byte - 0x37
        }
        if byte >= 0x61, byte <= 0x66 {
            return byte - 0x57
        }
        return nil
    }
}
