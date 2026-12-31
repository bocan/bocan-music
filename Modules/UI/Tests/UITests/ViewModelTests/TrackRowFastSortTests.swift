import Foundation
import Persistence
import Testing
@testable import UI

// MARK: - TrackRowFastSortTests

@Suite("TrackRowFastSort parity")
@MainActor
struct TrackRowFastSortTests {
    private static let titles = [
        "", "a", "A", "02", "2", "10", "Track 2", "Track 10",
        "Café", "Cafe\u{0301}", "café", "CAFÉ", "a-b", "a b", "a_b", "a.b",
        "002a", "02b", "ch", "cz", "ll", "m", "aa", "z", "Alpha", "alpha",
        "99999999999999999", "100000000000000000", "Song (Live)", "Song [Live]",
    ]

    private static let artists = [
        "", "A", "a", "The Beatles", "Beatles, The", "Café", "Cafe\u{0301}",
        "02", "10", "Track 2", "Track 10",
    ]

    private static let albums = [
        "", "Album", "album", "Abbey Road", "10", "2", "É", "E\u{0301}", "01", "1",
    ]

    private static let formats = ["flac", "mp3", "FLAC", "m4a", "opus", "wav", ""]
    private static let durations: [Double] = [0, 0.5, 1, 59.99, 60, 180.25, 3600]
    private static let sampleRates: [Int?] = [44100, 48000, 96000, nil]
    private static let bitDepths: [Int?] = [16, 24, nil]
    private static let bitrates: [Int?] = [128, 320, 0, nil]
    private static let channels: [Int?] = [1, 2, 6, nil]
    private static let lossless: [Bool?] = [true, false, nil]
    private static let trackNumbers: [Int?] = [nil, 0, 1, 2, 10, 2]
    private static let trackTotals: [Int?] = [nil, 0, 10, 2, 10]
    private static let discNumbers: [Int?] = [nil, 0, 1, 2, 1]
    private static let discTotals: [Int?] = [nil, 0, 1, 2, 2]
    private static let years: [Int?] = [nil, 0, 1969, 1999, 2000, 2024]
    private static let yearTexts: [String?] = [nil, "", "1969", "1999-12-31", "2024", "2024 "]
    private static let genres = ["", "Rock", "rock", "Jazz", "Électronique", "E\u{0301}lectronique"]
    private static let composers = ["", "A", "a", "Bach", "Bach, J.S."]
    private static let keys = ["", "C", "c", "F#m", "Bb"]
    private static let mbids = [
        "", "a", "A", "0001", "00001", "1", "b",
        "12345678-1234-1234-1234-123456789012",
    ]
    private static let bpmValues: [Double?] = [nil, 0, 60, 120.5, 180, 120.5]
    private static let playCounts = [0, 1, 2, 10, 2]
    private static let skipCounts = [0, 1, 5, 1]
    private static let lastPlayed: [Int64?] = [nil, 0, 1, 10, -1]
    private static let ratings = [0, 20, 50, 100, 50]
    private static let added = [Int64(0), 1, 10, 2, 100]
    private static let mtimes = [Int64(0), 1, 2, 100]
    private static let sizes: [Int64] = [0, 1, 100, 10000]

    private func makeRow(
        _ index: Int,
        title: String? = nil,
        artistName: String? = nil,
        albumName: String? = nil
    ) -> TrackRow {
        let track = Track(
            id: Int64(index + 1),
            fileURL: "file:///tmp/\(index).flac",
            fileSize: Self.sizes[index % Self.sizes.count],
            fileMtime: Self.mtimes[index % Self.mtimes.count],
            fileFormat: Self.formats[index % Self.formats.count],
            duration: Self.durations[index % Self.durations.count],
            sampleRate: Self.sampleRates[index % Self.sampleRates.count],
            bitDepth: Self.bitDepths[index % Self.bitDepths.count],
            bitrate: Self.bitrates[index % Self.bitrates.count],
            channelCount: Self.channels[index % Self.channels.count],
            isLossless: Self.lossless[index % Self.lossless.count],
            title: title ?? Self.titles[index % Self.titles.count],
            trackNumber: Self.trackNumbers[index % Self.trackNumbers.count],
            trackTotal: Self.trackTotals[index % Self.trackTotals.count],
            discNumber: Self.discNumbers[index % Self.discNumbers.count],
            discTotal: Self.discTotals[index % Self.discTotals.count],
            year: Self.years[index % Self.years.count],
            yearText: Self.yearTexts[index % Self.yearTexts.count],
            genre: Self.genres[index % Self.genres.count],
            composer: Self.composers[index % Self.composers.count],
            bpm: Self.bpmValues[index % Self.bpmValues.count],
            key: Self.keys[index % Self.keys.count],
            musicbrainzRecordingID: Self.mbids[index % Self.mbids.count],
            playCount: Self.playCounts[index % Self.playCounts.count],
            skipCount: Self.skipCounts[index % Self.skipCounts.count],
            lastPlayedAt: Self.lastPlayed[index % Self.lastPlayed.count],
            rating: Self.ratings[index % Self.ratings.count],
            loved: index % 2 == 0,
            excludedFromShuffle: index % 3 == 0,
            addedAt: Self.added[index % Self.added.count],
            updatedAt: Int64(index)
        )
        return TrackRow(
            track: track,
            artistName: artistName ?? Self.artists[index % Self.artists.count],
            albumName: albumName ?? Self.albums[index % Self.albums.count],
            albumCoverArtPath: index % 4 == 0 ? nil : "/tmp/art-\(index % 3).jpg"
        )
    }

    private func expectSortParity(
        _ rows: [TrackRow],
        _ comparators: [KeyPathComparator<TrackRow>],
        _ label: String
    ) {
        var expected = rows
        expected.sort(using: comparators)
        var actual = rows
        TrackRowFastSort.sortRows(&actual, using: comparators)
        #expect(actual.map(\.id) == expected.map(\.id), "sort mismatch: \(label)")
    }

    @Test("sortRows matches Array.sort for every column in both directions")
    func everyColumnMatchesFoundation() {
        let rows = (0 ..< 30).map { self.makeRow($0) }
        for entry in TrackRowFastSort.allMatchers {
            for order in [SortOrder.forward, SortOrder.reverse] {
                let comparator = entry.make(order)
                self.expectSortParity(
                    rows,
                    [comparator],
                    "\(String(describing: entry.column)) \(order)"
                )
            }
        }
    }

    @Test("sortRows matches Array.sort for multi-column chains and mixed directions")
    func multiColumnChainsMatchFoundation() {
        let rows = (0 ..< 30).map { self.makeRow($0) }
        let chains: [(String, [KeyPathComparator<TrackRow>])] = [
            (
                "default chain",
                TracksViewModel.defaultSortOrder
            ),
            (
                "title chain descending",
                [
                    KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: .reverse),
                    KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: .forward),
                ]
            ),
            (
                "genre chain",
                [
                    KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.discNumber, order: .forward),
                    KeyPathComparator(\TrackRow.trackNumber, order: .forward),
                ]
            ),
            (
                "numeric and string mix",
                [
                    KeyPathComparator(\TrackRow.playCount, order: .reverse),
                    KeyPathComparator(\TrackRow.rating, order: .forward),
                    KeyPathComparator(\TrackRow.duration, order: .reverse),
                    KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.databaseID, order: .reverse),
                ]
            ),
            (
                "triple packed path",
                [
                    KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: .forward),
                    KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: .reverse),
                    KeyPathComparator(\TrackRow.trackNumber, order: .forward),
                ]
            ),
        ]
        for (label, chain) in chains {
            self.expectSortParity(rows, chain, label)
        }
    }

    @Test("raw string fallback paths match Foundation for large unique lists")
    func rawStringFallbackMatchesFoundation() {
        let rows = (0 ..< 300).map { index in
            self.makeRow(
                index,
                title: String(format: "Track %03d", index % 137),
                artistName: String(format: "Artist %03d", index),
                albumName: String(format: "Album %03d", index % 200)
            )
        }
        let columns: [(String, (SortOrder) -> KeyPathComparator<TrackRow>)] = [
            ("title", { KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: $0) }),
            ("artistName", { KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: $0) }),
            ("albumName", { KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: $0) }),
        ]
        for (name, make) in columns {
            for order in [SortOrder.forward, SortOrder.reverse] {
                self.expectSortParity(rows, [make(order)], "raw fallback \(name) \(order)")
            }
        }
    }

    @Test("filterRows matches lowercased contains for ASCII and Unicode queries")
    func filterParity() {
        let rows = (0 ..< 30).map { self.makeRow($0) }
        let queries = [
            "", "hello", "HELLO", "a", "A", "z", "track", "Track 2", "10",
            "é", "É", "café", "Cafe\u{0301}", "CAFÉ", "live", "song (", " ",
            "abc", "missing", "999", "002", "-",
        ]
        for query in queries {
            let expected = query.isEmpty
                ? rows
                : rows.filter { $0.title.lowercased().contains(query.lowercased()) }
            let actual = TrackRowFastSort.filterRows(rows, matching: query)
            #expect(actual.map(\.id) == expected.map(\.id), "filter mismatch: \(query)")
        }
    }

    @Test("all printable ASCII single characters match Foundation")
    func allPrintableASCIIPairsMatchFoundation() {
        let table = TrackRowFastSort.currentASCIITable()
        let chars = (0x20 ... 0x7E).map { String(UnicodeScalar($0)) }
        for lhs in chars {
            for rhs in chars {
                #expect(
                    TrackRowFastSort.compareLocalizedStandard(lhs, rhs, table: table)
                        == lhs.localizedStandardCompare(rhs),
                    "standard mismatch: \(lhs.debugDescription) vs \(rhs.debugDescription)"
                )
                #expect(
                    TrackRowFastSort.compareLocalized(lhs, rhs, table: table)
                        == lhs.localizedCompare(rhs),
                    "localized mismatch: \(lhs.debugDescription) vs \(rhs.debugDescription)"
                )
            }
        }
    }

    @Test("ASCII comparison helpers match Foundation across sample pairs")
    func comparatorSamplesMatchFoundation() {
        let table = TrackRowFastSort.currentASCIITable()
        var samples = [
            "", " ", "  ", "a", "A", "z", "Z", "0", "00", "02", "2", "10",
            "Track 2", "Track 10", "Track 02", "a-b", "a b", "a_b", "a.b",
            "ch", "cz", "hz", "ll", "lz", "cs", "gy", "gz", "ly", "ny",
            "nz", "ty", "tz", "zs", "zz", "m", "aa", "002a", "02b",
            "99999999999999999", "100000000000000000",
            "Café", "Cafe\u{0301}", "ß", "İ", "\n", "\u{7F}",
        ]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let alphabet = Array(" 0123456789abABcz.-_".utf8)
        for _ in 0 ..< 30 {
            var bytes: [UInt8] = []
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let length = Int((state >> 33) % 12)
            for _ in 0 ..< length {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                bytes.append(alphabet[Int((state >> 33) % UInt64(alphabet.count))])
            }
            samples.append(String(bytes: bytes, encoding: .utf8) ?? "")
        }
        for lhs in samples {
            for rhs in samples {
                #expect(
                    TrackRowFastSort.compareLocalizedStandard(lhs, rhs, table: table)
                        == lhs.localizedStandardCompare(rhs),
                    "standard mismatch: \(lhs.debugDescription) vs \(rhs.debugDescription)"
                )
                #expect(
                    TrackRowFastSort.compareLocalized(lhs, rhs, table: table)
                        == lhs.localizedCompare(rhs),
                    "localized mismatch: \(lhs.debugDescription) vs \(rhs.debugDescription)"
                )
            }
        }
    }
}
