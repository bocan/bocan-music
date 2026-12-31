import Crypto
import Darwin
import Foundation
import Library
import Metadata
import Observability
import Persistence

// MARK: - Lyrics & Formatting

extension ManifestBuilder {
    private struct SidecarResolver {
        let preparedRoots: [PreparedRoot]
        let log: AppLogger
        var dirLRCCache: [String: Set<String>?] = [:]
        var lastDirPath = ""
        var lastDirValid = false
        var lastDirResult: Set<String>?
        var lastRootIdx: Int?
        var resolvedScopes: [Int: URL?] = [:]
        var activeScopes: [URL] = []
        var lrcScratch: [UInt8] = []
        var lineIndices: [Int] = []

        init(preparedRoots: [PreparedRoot], log: AppLogger) {
            self.preparedRoots = preparedRoots
            self.log = log
            self.lrcScratch.reserveCapacity(1024)
            self.lineIndices.reserveCapacity(64)
        }

        mutating func stopScopes() {
            for url in self.activeScopes {
                url.stopAccessingSecurityScopedResource()
            }
            self.activeScopes.removeAll()
        }

        mutating func sidecarLyricsHash(trackFilePath: String) -> String? {
            guard let slash = trackFilePath.utf8.lastIndex(of: 0x2F /* / */ ) else { return nil }
            let dirSlice = slash == trackFilePath.utf8.startIndex
                ? trackFilePath[trackFilePath.startIndex ... slash]
                : trackFilePath[..<slash]
            self.ensureSecurityScope(for: trackFilePath)
            let cached = self.cachedLRCFiles(for: dirSlice)
            guard let lrcPath = self.resolveLRCPath(for: trackFilePath, cached: cached) else { return nil }
            do {
                let text = try String(contentsOfFile: lrcPath, encoding: .utf8)
                let doc = LRCParser.parseDocument(text)
                return ManifestBuilder.hashDocument(doc, scratch: &self.lrcScratch, lineIndices: &self.lineIndices)
            } catch {
                self.log.warning("manifest.sidecar.readFailed", [
                    "file": (lrcPath as NSString).lastPathComponent,
                    "error": String(reflecting: error),
                ])
                return nil
            }
        }

        private mutating func ensureSecurityScope(for trackFilePath: String) {
            let rootIdx: Int?
            if let last = self.lastRootIdx, trackFilePath.hasPrefix(self.preparedRoots[last].prefix) {
                rootIdx = last
            } else {
                let found = self.preparedRoots.firstIndex { trackFilePath.hasPrefix($0.prefix) }
                self.lastRootIdx = found
                rootIdx = found
            }
            guard let rootIdx, self.resolvedScopes[rootIdx] == nil else { return }
            var isStale = false
            do {
                let scoped = try URL(
                    resolvingBookmarkData: self.preparedRoots[rootIdx].root.bookmark,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if scoped.startAccessingSecurityScopedResource() {
                    self.resolvedScopes[rootIdx] = scoped
                    self.activeScopes.append(scoped)
                } else {
                    self.resolvedScopes[rootIdx] = .some(nil)
                }
            } catch {
                self.log.warning("manifest.sidecar.bookmarkUnresolvable", [
                    "root": self.preparedRoots[rootIdx].root.path,
                    "error": String(reflecting: error),
                ])
                self.resolvedScopes[rootIdx] = .some(nil)
            }
        }

        private mutating func cachedLRCFiles(for dirSlice: Substring) -> Set<String>? {
            if self.lastDirValid, dirSlice == self.lastDirPath[...] {
                return self.lastDirResult
            }
            let dirPath = String(dirSlice)
            let cached: Set<String>?
            if let entry = self.dirLRCCache[dirPath] {
                cached = entry
            } else {
                let scanned = ManifestBuilder.scanLRCFiles(inDirectory: dirPath)
                self.dirLRCCache[dirPath] = scanned
                cached = scanned
            }
            self.lastDirPath = dirPath
            self.lastDirValid = true
            self.lastDirResult = cached
            return cached
        }

        private func resolveLRCPath(for trackFilePath: String, cached: Set<String>?) -> String? {
            let candidate = ManifestBuilder.swapExtension(trackFilePath, to: "lrc")
            if let lrcNames = cached {
                guard !lrcNames.isEmpty, let lrcSlash = candidate.lastIndex(of: "/") else { return nil }
                let fileNameLower = candidate[candidate.index(after: lrcSlash)...].lowercased()
                return lrcNames.contains(fileNameLower) ? candidate : nil
            }
            return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
        }
    }

    static func populateLyricsHashes(
        in tracks: inout [ManifestTrack],
        filePaths: [String],
        lyricsByTrackID: [Int64: Lyrics],
        priority: LyricsSourcePriority,
        preparedRoots: [PreparedRoot],
        log: AppLogger = AppLogger.make(.sync)
    ) {
        var resolver = SidecarResolver(preparedRoots: preparedRoots, log: log)
        defer { resolver.stopScopes() }

        for index in tracks.indices {
            let row = lyricsByTrackID[tracks[index].id]
            tracks[index].lyricsHash = Self.resolveLyricsHash(
                row: row,
                filePath: filePaths[index],
                priority: priority,
                resolver: &resolver
            )
        }
    }

    private static func resolveLyricsHash(
        row: Lyrics?,
        filePath: String,
        priority: LyricsSourcePriority,
        resolver: inout SidecarResolver
    ) -> String? {
        if let row, row.source == "user" {
            return self.lyricsHash(for: row, scratch: &resolver.lrcScratch, lineIndices: &resolver.lineIndices)
        }
        let hashRow: (Lyrics, inout SidecarResolver) -> String? = { lyrics, res in
            Self.lyricsHash(for: lyrics, scratch: &res.lrcScratch, lineIndices: &res.lineIndices)
        }
        switch priority {
        case .preferSynced:
            if let sidecar = resolver.sidecarLyricsHash(trackFilePath: filePath) {
                return sidecar
            }
            if let row, row.source == "embedded", row.isSynced {
                return hashRow(row, &resolver)
            }
            if let row, row.source == "lrclib" || row.source == "embedded" {
                return hashRow(row, &resolver)
            }
            return nil

        case .preferEmbedded, .preferUser:
            if let row, row.source == "embedded", row.isSynced {
                return hashRow(row, &resolver)
            }
            if let sidecar = resolver.sidecarLyricsHash(trackFilePath: filePath) {
                return sidecar
            }
            if let row, row.source == "embedded" || row.source == "lrclib" {
                return hashRow(row, &resolver)
            }
            return nil
        }
    }

    /// Scans a directory once via POSIX `opendir`/`readdir` for `.lrc` entries.
    private static func scanLRCFiles(inDirectory path: String) -> Set<String>? {
        guard let dir = path.withCString({ opendir($0) }) else {
            let err = errno
            return (err == ENOENT || err == ENOTDIR) ? [] : nil
        }
        defer { closedir(dir) }

        var lrcNames: Set<String> = []
        while let entryPtr = readdir(dir) {
            let nameLen = Int(entryPtr.pointee.d_namlen)
            guard nameLen >= 5 else { continue }
            let isLRC = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                    buf[nameLen - 4] == 0x2E
                        && (buf[nameLen - 3] | 0x20) == 0x6C
                        && (buf[nameLen - 2] | 0x20) == 0x72
                        && (buf[nameLen - 1] | 0x20) == 0x63
                }
            }
            guard isLRC else { continue }
            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                    String(bytes: UnsafeBufferPointer(start: buf, count: nameLen), encoding: .utf8)?.lowercased()
                }
            }
            if let name {
                lrcNames.insert(name)
            }
        }
        return lrcNames
    }

    private static func lyricsHash(
        for row: Lyrics,
        scratch: inout [UInt8],
        lineIndices: inout [Int]
    ) -> String? {
        guard let text = row.lyricsText, !text.isEmpty else { return nil }
        var doc = LRCParser.parseDocument(text)
        if row.offsetMS != 0 {
            switch doc {
            case let .synced(lines, existingOffset):
                doc = .synced(lines: lines, offsetMS: existingOffset + row.offsetMS)

            case .unsynced:
                break
            }
        }
        return Self.hashDocument(doc, scratch: &scratch, lineIndices: &lineIndices)
    }

    /// Computes SHA-256 of `doc.toLRC()` directly into a reusable UTF-8 scratch buffer.
    static func hashDocument(
        _ doc: LyricsDocument,
        scratch: inout [UInt8],
        lineIndices: inout [Int]
    ) -> String {
        switch doc {
        case var .unsynced(text):
            let digest = text.withUTF8 { SHA256.hash(data: $0) }
            return Self.hexString(digest)

        case let .synced(lines, offsetMS):
            scratch.removeAll(keepingCapacity: true)
            if offsetMS != 0 {
                scratch.append(contentsOf: "[offset:".utf8)
                Self.appendASCIIInt(offsetMS, to: &scratch)
                scratch.append(0x5D /* ] */ )
                if !lines.isEmpty {
                    scratch.append(0x0A /* \n */ )
                }
            }
            Self.appendSortedLRCLines(lines, to: &scratch, lineIndices: &lineIndices)
            let digest = scratch.withUnsafeBytes { SHA256.hash(data: $0) }
            return Self.hexString(digest)
        }
    }

    private static func appendSortedLRCLines(
        _ lines: [LyricsDocument.LyricsLine],
        to scratch: inout [UInt8],
        lineIndices: inout [Int]
    ) {
        var isSorted = true
        if lines.count > 1 {
            var prev = lines[0].start
            for idx in 1 ..< lines.count {
                let cur = lines[idx].start
                if cur < prev {
                    isSorted = false
                    break
                }
                prev = cur
            }
        }
        if isSorted {
            for idx in lines.indices {
                if idx > 0 {
                    scratch.append(0x0A /* \n */ )
                }
                Self.appendLRCLine(lines[idx], to: &scratch)
            }
            return
        }
        lineIndices.removeAll(keepingCapacity: true)
        lineIndices.reserveCapacity(lines.count)
        lineIndices.append(contentsOf: lines.indices)
        lineIndices.sort { lines[$0].start < lines[$1].start }
        for pos in lineIndices.indices {
            if pos > 0 {
                scratch.append(0x0A /* \n */ )
            }
            Self.appendLRCLine(lines[lineIndices[pos]], to: &scratch)
        }
    }

    @inline(__always)
    private static func appendLRCLine(_ line: LyricsDocument.LyricsLine, to out: inout [UInt8]) {
        let total = max(0, line.start)
        let mins = Int(total) / 60
        let secs = total - Double(mins * 60)
        let secInt = Int(secs)
        let cents = Int((secs - Double(secInt)) * 100)

        out.append(0x5B /* [ */ )
        if mins < 100 {
            out.append(UInt8(0x30 + mins / 10))
            out.append(UInt8(0x30 + mins % 10))
        } else {
            Self.appendASCIIInt(mins, to: &out)
        }
        out.append(0x3A /* : */ )
        out.append(UInt8(0x30 + secInt / 10))
        out.append(UInt8(0x30 + secInt % 10))
        out.append(0x2E /* . */ )
        out.append(UInt8(0x30 + cents / 10))
        out.append(UInt8(0x30 + cents % 10))
        out.append(0x5D /* ] */ )
        out.append(contentsOf: line.text.utf8)
    }

    @inline(__always)
    private static func appendASCIIInt(_ value: Int, to out: inout [UInt8]) {
        if value == 0 {
            out.append(0x30)
            return
        }
        var remaining = value
        if remaining < 0 {
            if remaining == Int.min {
                out.append(contentsOf: String(value).utf8)
                return
            }
            out.append(0x2D /* - */ )
            remaining = -remaining
        }
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 20) { buf in
            var count = 0
            while remaining > 0 {
                let quotient = remaining / 10
                buf[19 - count] = UInt8(0x30 + (remaining - quotient * 10))
                remaining = quotient
                count += 1
            }
            if let base = buf.baseAddress {
                out.append(contentsOf: UnsafeBufferPointer(start: base + (20 - count), count: count))
            }
        }
    }

    // MARK: - Hex & MIME helpers

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func hexString(_ digest: SHA256Digest, byteCount: Int = 32) -> String {
        let outCount = byteCount * 2
        return String(unsafeUninitializedCapacity: outCount) { dst in
            var idx = 0
            for byte in digest {
                guard idx < outCount else { break }
                dst[idx] = Self.hexDigits[Int(byte >> 4)]
                dst[idx + 1] = Self.hexDigits[Int(byte & 0x0F)]
                idx += 2
            }
            return idx
        }
    }

    static func sha256HexPrefix32(_ string: String) -> String {
        var copy = string
        let digest = copy.withUTF8 { SHA256.hash(data: $0) }
        return Self.hexString(digest, byteCount: 16)
    }

    /// Mirrors `DownloadStore.fileExtension(forMIME:)`.
    static func audioExtension(forMIME mime: String?) -> String {
        guard let mime else { return "mp3" }
        let key = (mime.split(separator: ";", maxSplits: 1).first.map(String.init) ?? mime)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return switch key {
        case "audio/mpeg", "audio/mp3":
            "mp3"

        case "audio/mp4", "audio/x-m4a":
            "m4a"

        case "audio/aac":
            "aac"

        case "audio/ogg":
            "ogg"

        case "audio/opus":
            "opus"

        case "audio/wav", "audio/x-wav":
            "wav"

        case "audio/flac":
            "flac"

        default:
            "mp3"
        }
    }

    // MARK: - Formatting

    /// Zero-allocation UTC ISO-8601 formatter (`YYYY-MM-DDTHH:MM:SSZ`).
    static func iso8601String(_ date: Date) -> String {
        let rawSeconds = date.timeIntervalSince1970
        // Keep the floor conversion inside Int64 and inside the 1582 Gregorian
        // cutover to 9999 CE range the manual calendar arithmetic supports.
        guard rawSeconds.isFinite,
              rawSeconds >= -12_219_292_800,
              rawSeconds < 253_402_300_800 else {
            return Self.fallbackISO8601(date)
        }
        let totalSeconds = Int64(floor(rawSeconds))
        var days = totalSeconds / 86400
        var sod = totalSeconds - days * 86400
        if sod < 0 {
            sod += 86400
            days -= 1
        }
        let civil = days + 719_468
        let era = (civil >= 0 ? civil : civil - 146_096) / 146_097
        let doe = civil - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        var year = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        if month <= 2 {
            year += 1
        }
        guard year >= 0, year <= 9999 else {
            return Self.fallbackISO8601(date)
        }
        return Self.formatISO8601(year: Int(year), month: month, day: day, secondsOfDay: Int(sod))
    }

    private static func fallbackISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func formatISO8601(year: Int, month: Int, day: Int, secondsOfDay: Int) -> String {
        let hour = secondsOfDay / 3600
        let rem = secondsOfDay % 3600
        let minute = rem / 60
        let second = rem % 60
        return String(unsafeUninitializedCapacity: 20) { dst in
            dst[0] = UInt8(0x30 + (year / 1000))
            dst[1] = UInt8(0x30 + ((year / 100) % 10))
            dst[2] = UInt8(0x30 + ((year / 10) % 10))
            dst[3] = UInt8(0x30 + (year % 10))
            dst[4] = 0x2D
            dst[5] = UInt8(0x30 + (month / 10))
            dst[6] = UInt8(0x30 + (month % 10))
            dst[7] = 0x2D
            dst[8] = UInt8(0x30 + (day / 10))
            dst[9] = UInt8(0x30 + (day % 10))
            dst[10] = 0x54
            dst[11] = UInt8(0x30 + (hour / 10))
            dst[12] = UInt8(0x30 + (hour % 10))
            dst[13] = 0x3A
            dst[14] = UInt8(0x30 + (minute / 10))
            dst[15] = UInt8(0x30 + (minute % 10))
            dst[16] = 0x3A
            dst[17] = UInt8(0x30 + (second / 10))
            dst[18] = UInt8(0x30 + (second % 10))
            dst[19] = 0x5A
            return 20
        }
    }
}
