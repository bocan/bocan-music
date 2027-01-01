import Foundation
import GRDB
import Persistence
import SQLite3

// MARK: - Query-driven O(N + M) batch resolver

/// Byte-exact lookup key. Swift `String` equality treats canonically equivalent
/// Unicode as equal, while the SQLite lookup path compares stored UTF-8 bytes.
struct ResolverByteKey: Hashable, Sendable {
    let bytes: [UInt8]

    init(_ string: String) {
        self.bytes = Array(string.utf8)
    }

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

struct ResolverPreparedEntry: Sendable {
    let url: ResolverByteKey?
    let altURL: ResolverByteKey?
    let filenameKey: ResolverByteKey?
    let titleKey: ResolverByteKey?
    let artistKey: ResolverByteKey?
    let durationHint: TimeInterval?
}

struct ResolverMetaCandidate: Sendable {
    let id: Int64
    let artistKey: ResolverByteKey?
    let duration: Double
}

struct ResolverScanAccumulator {
    var byURL: [ResolverByteKey: Int64] = [:]
    var byFilename: [ResolverByteKey: Int64] = [:]
    var byTitle: [ResolverByteKey: [ResolverMetaCandidate]] = [:]
    var scratch: [UInt8] = []

    init(urlCount: Int, filenameCount: Int, titleCount: Int) {
        self.byURL.reserveCapacity(urlCount)
        self.byFilename.reserveCapacity(filenameCount)
        self.byTitle.reserveCapacity(titleCount)
        self.scratch.reserveCapacity(128)
    }
}

struct ResolverBatchMatches: Sendable {
    let byURL: [ResolverByteKey: Int64]
    let byFilename: [ResolverByteKey: Int64]
    let byTitle: [ResolverByteKey: [ResolverMetaCandidate]]

    func resolve(_ entry: ResolverPreparedEntry, tolerance: TimeInterval) -> Int64? {
        if let url = entry.url, let id = self.byURL[url] {
            return id
        }
        if let alt = entry.altURL, let id = self.byURL[alt] {
            return id
        }
        if let fname = entry.filenameKey, let id = self.byFilename[fname] {
            return id
        }
        guard let titleKey = entry.titleKey,
              let candidates = self.byTitle[titleKey], !candidates.isEmpty else {
            return nil
        }
        let filterArtist = entry.artistKey != nil
        guard let target = entry.durationHint else {
            return candidates.first { !filterArtist || $0.artistKey == entry.artistKey }?.id
        }
        var bestID: Int64?
        var bestDiff = Double.infinity
        for candidate in candidates where !filterArtist || candidate.artistKey == entry.artistKey {
            let diff = abs(candidate.duration - target)
            if diff <= tolerance, diff < bestDiff {
                bestDiff = diff
                bestID = candidate.id
            }
        }
        return bestID
    }
}

struct ResolverBatchQuery: Sendable {
    let prepared: [ResolverPreparedEntry]
    let wantedURLs: Set<ResolverByteKey>
    let wantedFilenames: Set<ResolverByteKey>
    let wantedTitles: Set<ResolverByteKey>

    init(entries: [PlaylistPayload.Entry]) {
        var prepared: [ResolverPreparedEntry] = []
        prepared.reserveCapacity(entries.count)
        var wantedURLs: Set<ResolverByteKey> = []
        var wantedFilenames: Set<ResolverByteKey> = []
        var wantedTitles: Set<ResolverByteKey> = []
        wantedURLs.reserveCapacity(entries.count)
        wantedFilenames.reserveCapacity(entries.count)
        wantedTitles.reserveCapacity(entries.count)

        for entry in entries {
            prepared.append(Self.prepare(
                entry,
                wantedURLs: &wantedURLs,
                wantedFilenames: &wantedFilenames,
                wantedTitles: &wantedTitles
            ))
        }
        self.prepared = prepared
        self.wantedURLs = wantedURLs
        self.wantedFilenames = wantedFilenames
        self.wantedTitles = wantedTitles
    }

    private static func prepare(
        _ entry: PlaylistPayload.Entry,
        wantedURLs: inout Set<ResolverByteKey>,
        wantedFilenames: inout Set<ResolverByteKey>,
        wantedTitles: inout Set<ResolverByteKey>
    ) -> ResolverPreparedEntry {
        var normURL: ResolverByteKey?
        var altNorm: ResolverByteKey?
        var filenameKey: ResolverByteKey?
        if let url = entry.absoluteURL {
            let norm = Self.nfc(url.absoluteString)
            normURL = ResolverByteKey(norm)
            wantedURLs.insert(ResolverByteKey(norm))
            let alt = Self.nfc(URL(fileURLWithPath: url.path).absoluteString)
            if alt != norm {
                altNorm = ResolverByteKey(alt)
                wantedURLs.insert(ResolverByteKey(alt))
            }
            let fname = url.lastPathComponent
            if !fname.isEmpty {
                let key = ResolverByteKey(Self.asciiLower(Self.nfc(fname)))
                filenameKey = key
                wantedFilenames.insert(key)
            }
        }
        var titleKey: ResolverByteKey?
        var artistKey: ResolverByteKey?
        if let title = entry.titleHint, !title.isEmpty {
            let key = ResolverByteKey(Self.asciiLower(Self.nfc(title)))
            titleKey = key
            wantedTitles.insert(key)
            if let artist = entry.artistHint, !artist.isEmpty {
                artistKey = ResolverByteKey(Self.asciiLower(Self.nfc(artist)))
            }
        }
        return ResolverPreparedEntry(
            url: normURL,
            altURL: altNorm,
            filenameKey: filenameKey,
            titleKey: titleKey,
            artistKey: artistKey,
            durationHint: entry.durationHint
        )
    }

    func scan(_ db: GRDB.Database) throws -> ResolverBatchMatches {
        let sql = """
        SELECT tracks.id, tracks.file_url, tracks.title, artists.name, tracks.duration, tracks.disabled
        FROM tracks
        LEFT JOIN artists ON artists.id = tracks.artist_id
        ORDER BY tracks.id
        """
        guard let conn = db.sqliteConnection else {
            return try self.scanCursor(db, sql: sql)
        }
        return try self.scanPrepared(conn, sql: sql)
    }

    private func scanCursor(_ db: GRDB.Database, sql: String) throws -> ResolverBatchMatches {
        var acc = ResolverScanAccumulator(
            urlCount: self.wantedURLs.count,
            filenameCount: self.wantedFilenames.count,
            titleCount: self.wantedTitles.count
        )
        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            self.ingestCursorRow(row, into: &acc)
        }
        return ResolverBatchMatches(byURL: acc.byURL, byFilename: acc.byFilename, byTitle: acc.byTitle)
    }

    private func ingestCursorRow(_ row: Row, into acc: inout ResolverScanAccumulator) {
        let id: Int64 = row[0]
        let fileURL: String = row[1]
        let disabled = (row[5] as Int64) != 0
        let urlKey = ResolverByteKey(fileURL)
        if !self.wantedURLs.isEmpty, self.wantedURLs.contains(urlKey), acc.byURL[urlKey] == nil {
            acc.byURL[urlKey] = id
        }
        guard !disabled else { return }
        if !self.wantedFilenames.isEmpty, let slash = fileURL.lastIndex(of: "/") {
            let tail = String(fileURL[fileURL.index(after: slash)...])
            if !tail.isEmpty {
                let key = ResolverByteKey(Self.asciiLower(tail))
                if self.wantedFilenames.contains(key), acc.byFilename[key] == nil {
                    acc.byFilename[key] = id
                }
            }
        }
        if !self.wantedTitles.isEmpty, let title: String = row[2], !title.isEmpty {
            let key = ResolverByteKey(Self.asciiLower(title))
            if self.wantedTitles.contains(key) {
                let artistKey = (row[3] as String?).map { ResolverByteKey(Self.asciiLower($0)) }
                acc.byTitle[key, default: []].append(ResolverMetaCandidate(id: id, artistKey: artistKey, duration: row[4]))
            }
        }
    }

    private func scanPrepared(_ conn: OpaquePointer, sql: String) throws -> ResolverBatchMatches {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: String(cString: sqlite3_errmsg(conn)))
        }
        defer { sqlite3_finalize(stmt) }
        var acc = ResolverScanAccumulator(
            urlCount: self.wantedURLs.count,
            filenameCount: self.wantedFilenames.count,
            titleCount: self.wantedTitles.count
        )
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                self.ingestSQLiteRow(stmt, into: &acc)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw DatabaseError(resultCode: ResultCode(rawValue: step), message: String(cString: sqlite3_errmsg(conn)))
            }
        }
        return ResolverBatchMatches(byURL: acc.byURL, byFilename: acc.byFilename, byTitle: acc.byTitle)
    }

    private func ingestSQLiteRow(_ stmt: OpaquePointer, into acc: inout ResolverScanAccumulator) {
        let id = sqlite3_column_int64(stmt, 0)
        let disabled = sqlite3_column_int64(stmt, 5) != 0
        if let urlPtr = sqlite3_column_text(stmt, 1) {
            self.ingestURL(urlPtr, len: Int(sqlite3_column_bytes(stmt, 1)), id: id, disabled: disabled, into: &acc)
        }
        guard !disabled, !self.wantedTitles.isEmpty, let titlePtr = sqlite3_column_text(stmt, 2) else { return }
        let titleLen = Int(sqlite3_column_bytes(stmt, 2))
        guard titleLen > 0 else { return }
        let titleKey = ResolverByteKey(Self.asciiLowerUTF8(titlePtr, len: titleLen, scratch: &acc.scratch))
        guard self.wantedTitles.contains(titleKey) else { return }
        let artistKey = sqlite3_column_text(stmt, 3).map {
            ResolverByteKey(Self.asciiLowerUTF8($0, len: Int(sqlite3_column_bytes(stmt, 3)), scratch: &acc.scratch))
        }
        acc.byTitle[titleKey, default: []].append(ResolverMetaCandidate(
            id: id,
            artistKey: artistKey,
            duration: sqlite3_column_double(stmt, 4)
        ))
    }

    private func ingestURL(
        _ urlPtr: UnsafePointer<UInt8>,
        len urlLen: Int,
        id: Int64,
        disabled: Bool,
        into acc: inout ResolverScanAccumulator
    ) {
        if !self.wantedURLs.isEmpty {
            let urlStr = String(bytes: UnsafeBufferPointer(start: urlPtr, count: urlLen), encoding: .utf8) ?? ""
            let urlKey = ResolverByteKey(urlStr)
            if self.wantedURLs.contains(urlKey), acc.byURL[urlKey] == nil {
                acc.byURL[urlKey] = id
            }
        }
        guard !disabled, !self.wantedFilenames.isEmpty else { return }
        var slash = urlLen - 1
        while slash >= 0, urlPtr[slash] != 0x2F {
            slash -= 1
        }
        if slash >= 0, slash + 1 < urlLen {
            let key = ResolverByteKey(Self.asciiLowerUTF8(
                urlPtr + slash + 1,
                len: urlLen - slash - 1,
                scratch: &acc.scratch
            ))
            if self.wantedFilenames.contains(key), acc.byFilename[key] == nil {
                acc.byFilename[key] = id
            }
        }
    }

    private static func nfc(_ str: String) -> String {
        str.utf8.allSatisfy { $0 < 0x80 } ? str : str.precomposedStringWithCanonicalMapping
    }

    private static func asciiLower(_ str: String) -> String {
        guard str.utf8.contains(where: { $0 >= 0x41 && $0 <= 0x5A }) else { return str }
        let bytes = str.utf8.map { byte in (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte }
        return String(bytes: bytes, encoding: .utf8) ?? str
    }

    private static func asciiLowerUTF8(_ ptr: UnsafePointer<UInt8>, len: Int, scratch: inout [UInt8]) -> String {
        var hasUpper = false
        for idx in 0 ..< len where ptr[idx] >= 0x41 && ptr[idx] <= 0x5A {
            hasUpper = true
            break
        }
        guard hasUpper else {
            return String(bytes: UnsafeBufferPointer(start: ptr, count: len), encoding: .utf8) ?? ""
        }
        scratch.removeAll(keepingCapacity: true)
        for idx in 0 ..< len {
            let byte = ptr[idx]
            scratch.append((byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte)
        }
        return String(bytes: scratch, encoding: .utf8) ?? ""
    }
}
