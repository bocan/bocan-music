import Foundation

// MARK: - Comparator decoding & column key extraction

extension TrackRowFastSort {
    enum ColumnSpec {
        case title
        case artistName
        case albumName
        case yearText
        case genre
        case fileFormat
        case composer
        case key
        case musicBrainzRecordingID
        case year
        case trackNumber
        case trackTotal
        case discNumber
        case discTotal
        case playCount
        case rating
        case bitrate
        case sampleRate
        case shuffleSortKey
        case lovedSortKey
        case bitDepth
        case channelCount
        case isLossless
        case skipCount
        case databaseID
        case addedAt
        case lastPlayedAt
        case fileSize
        case fileMtime
        case duration
        case bpm
    }

    struct ResolvedSpec {
        let column: ColumnSpec
        let ascending: Bool
    }

    static let allMatchers: [(column: ColumnSpec, make: (SortOrder) -> KeyPathComparator<TrackRow>)] = [
        (.title, { KeyPathComparator(\TrackRow.title, comparator: .localizedStandard, order: $0) }),
        (.artistName, { KeyPathComparator(\TrackRow.artistName, comparator: .localizedStandard, order: $0) }),
        (.albumName, { KeyPathComparator(\TrackRow.albumName, comparator: .localizedStandard, order: $0) }),
        (.yearText, { KeyPathComparator(\TrackRow.yearText, comparator: .localizedStandard, order: $0) }),
        (.genre, { KeyPathComparator(\TrackRow.genre, comparator: .localizedStandard, order: $0) }),
        (.fileFormat, { KeyPathComparator(\TrackRow.fileFormat, comparator: .localizedStandard, order: $0) }),
        (.composer, { KeyPathComparator(\TrackRow.composer, comparator: .localizedStandard, order: $0) }),
        (.key, { KeyPathComparator(\TrackRow.key, comparator: .localizedStandard, order: $0) }),
        (.musicBrainzRecordingID, { KeyPathComparator(\TrackRow.musicBrainzRecordingID, comparator: .localizedStandard, order: $0) }),
        (.trackNumber, { KeyPathComparator(\TrackRow.trackNumber, order: $0) }),
        (.trackTotal, { KeyPathComparator(\TrackRow.trackTotal, order: $0) }),
        (.discNumber, { KeyPathComparator(\TrackRow.discNumber, order: $0) }),
        (.discTotal, { KeyPathComparator(\TrackRow.discTotal, order: $0) }),
        (.year, { KeyPathComparator(\TrackRow.year, order: $0) }),
        (.playCount, { KeyPathComparator(\TrackRow.playCount, order: $0) }),
        (.rating, { KeyPathComparator(\TrackRow.rating, order: $0) }),
        (.bitrate, { KeyPathComparator(\TrackRow.bitrate, order: $0) }),
        (.sampleRate, { KeyPathComparator(\TrackRow.sampleRate, order: $0) }),
        (.shuffleSortKey, { KeyPathComparator(\TrackRow.shuffleSortKey, order: $0) }),
        (.lovedSortKey, { KeyPathComparator(\TrackRow.lovedSortKey, order: $0) }),
        (.bitDepth, { KeyPathComparator(\TrackRow.bitDepth, order: $0) }),
        (.channelCount, { KeyPathComparator(\TrackRow.channelCount, order: $0) }),
        (.isLossless, { KeyPathComparator(\TrackRow.isLossless, order: $0) }),
        (.skipCount, { KeyPathComparator(\TrackRow.skipCount, order: $0) }),
        (.databaseID, { KeyPathComparator(\TrackRow.databaseID, order: $0) }),
        (.addedAt, { KeyPathComparator(\TrackRow.addedAt, order: $0) }),
        (.lastPlayedAt, { KeyPathComparator(\TrackRow.lastPlayedAt, order: $0) }),
        (.fileSize, { KeyPathComparator(\TrackRow.fileSize, order: $0) }),
        (.fileMtime, { KeyPathComparator(\TrackRow.fileMtime, order: $0) }),
        (.duration, { KeyPathComparator(\TrackRow.duration, order: $0) }),
        (.bpm, { KeyPathComparator(\TrackRow.bpm, order: $0) }),
    ]

    static func resolve(_ comparators: [KeyPathComparator<TrackRow>]) -> [ResolvedSpec]? {
        var specs: [ResolvedSpec] = []
        specs.reserveCapacity(comparators.count)
        for comp in comparators {
            let ord = comp.order
            guard let match = Self.allMatchers.first(where: { comp == $0.make(ord) }) else {
                return nil
            }
            specs.append(ResolvedSpec(column: match.column, ascending: ord == .forward))
        }
        return specs
    }

    enum ColumnKeyBuffer {
        case rankedString(ContiguousArray<UInt32>)
        case rawString(ContiguousArray<String>, ContiguousArray<UInt64>)
        case int(ContiguousArray<Int>)
        case int64(ContiguousArray<Int64>)
        case double(ContiguousArray<Double>)
    }

    static func buildStringRanks(
        _ rows: [TrackRow],
        extract: (TrackRow) -> String,
        table: LocaleASCIITable
    ) -> ColumnKeyBuffer {
        let count = rows.count
        var uniqueMap: [String: UInt32] = [:]
        uniqueMap.reserveCapacity(min(count, 1024))
        var uniqueList: [String] = []
        var rowToUnique = ContiguousArray<UInt32>()
        rowToUnique.reserveCapacity(count)
        let maxUnique = max(64, count / 2)
        for row in rows {
            let val = extract(row)
            if let existing = uniqueMap[val] {
                // Swift String equality treats canonical variants as equal, but
                // localizedStandardCompare can order them differently. Keep
                // exact UTF-8 equality for rank compression and fall back to
                // the raw buffer when two variants collide.
                if uniqueList[Int(existing)].utf8.elementsEqual(val.utf8) {
                    rowToUnique.append(existing)
                } else {
                    return Self.buildRawStringBuffer(rows, extract: extract, table: table)
                }
            } else {
                if uniqueList.count >= maxUnique {
                    return Self.buildRawStringBuffer(rows, extract: extract, table: table)
                }
                let idx = UInt32(uniqueList.count)
                uniqueMap[val] = idx
                uniqueList.append(val)
                rowToUnique.append(idx)
            }
        }
        let rankOfUnique = Self.rankUniqueStrings(uniqueList, table: table)
        for idx in 0 ..< count {
            rowToUnique[idx] = rankOfUnique[Int(rowToUnique[idx])]
        }
        return .rankedString(rowToUnique)
    }

    private static func rankUniqueStrings(
        _ uniqueList: [String],
        table: LocaleASCIITable
    ) -> ContiguousArray<UInt32> {
        let uniqueCount = uniqueList.count
        var orderIdx = ContiguousArray<UInt32>(0 ..< UInt32(uniqueCount))
        if table.isValid {
            var prefixes = ContiguousArray<UInt64>()
            prefixes.reserveCapacity(uniqueCount)
            table.baseRank.withUnsafeBufferPointer { baseRank in
                for str in uniqueList {
                    prefixes.append(Self.safePrefixKey(str, baseRank: baseRank))
                }
            }
            orderIdx.sort { lhs, rhs in
                if let decided = Self.comparePrefixKeys(prefixes[Int(lhs)], prefixes[Int(rhs)]) {
                    return decided == .orderedAscending
                }
                return Self.compareLocalizedStandard(uniqueList[Int(lhs)], uniqueList[Int(rhs)], table: table) == .orderedAscending
            }
        } else {
            orderIdx.sort {
                uniqueList[Int($0)].localizedStandardCompare(uniqueList[Int($1)]) == .orderedAscending
            }
        }
        var rankOfUnique = ContiguousArray<UInt32>(repeating: 0, count: uniqueCount)
        for sortedRank in 0 ..< uniqueCount {
            rankOfUnique[Int(orderIdx[sortedRank])] = UInt32(sortedRank)
        }
        return rankOfUnique
    }

    static func buildRawStringBuffer(
        _ rows: [TrackRow],
        extract: (TrackRow) -> String,
        table: LocaleASCIITable
    ) -> ColumnKeyBuffer {
        let count = rows.count
        var strs = ContiguousArray<String>()
        strs.reserveCapacity(count)
        var prefixes = ContiguousArray<UInt64>()
        prefixes.reserveCapacity(count)
        table.baseRank.withUnsafeBufferPointer { baseRank in
            for row in rows {
                let val = extract(row)
                strs.append(val)
                prefixes.append(table.isValid ? Self.safePrefixKey(val, baseRank: baseRank) : 0xFF00_0000_0000_0000)
            }
        }
        return .rawString(strs, prefixes)
    }

    static func stringExtractor(for column: ColumnSpec) -> ((TrackRow) -> String)? {
        switch column {
        case .title:
            { $0.title }

        case .artistName:
            { $0.artistName }

        case .albumName:
            { $0.albumName }

        case .yearText:
            { $0.yearText }

        case .genre:
            { $0.genre }

        case .fileFormat:
            { $0.fileFormat }

        case .composer:
            { $0.composer }

        case .key:
            { $0.key }

        case .musicBrainzRecordingID:
            { $0.musicBrainzRecordingID }

        default:
            nil
        }
    }

    static func intExtractor(for column: ColumnSpec) -> ((TrackRow) -> Int)? {
        switch column {
        case .trackNumber:
            { $0.trackNumber }

        case .trackTotal:
            { $0.trackTotal }

        case .discNumber:
            { $0.discNumber }

        case .discTotal:
            { $0.discTotal }

        case .year:
            { $0.year }

        case .playCount:
            { $0.playCount }

        case .rating:
            { $0.rating }

        case .bitrate:
            { $0.bitrate }

        case .sampleRate:
            { $0.sampleRate }

        case .shuffleSortKey:
            { $0.shuffleSortKey }

        case .lovedSortKey:
            { $0.lovedSortKey }

        case .bitDepth:
            { $0.bitDepth }

        case .channelCount:
            { $0.channelCount }

        case .isLossless:
            { $0.isLossless }

        case .skipCount:
            { $0.skipCount }

        default:
            nil
        }
    }

    static func int64Extractor(for column: ColumnSpec) -> ((TrackRow) -> Int64)? {
        switch column {
        case .databaseID:
            { $0.databaseID }

        case .addedAt:
            { $0.addedAt }

        case .lastPlayedAt:
            { $0.lastPlayedAt }

        case .fileSize:
            { $0.fileSize }

        case .fileMtime:
            { $0.fileMtime }

        default:
            nil
        }
    }

    static func doubleExtractor(for column: ColumnSpec) -> ((TrackRow) -> Double)? {
        switch column {
        case .duration:
            { $0.duration }

        case .bpm:
            { $0.bpm }

        default:
            nil
        }
    }
}
