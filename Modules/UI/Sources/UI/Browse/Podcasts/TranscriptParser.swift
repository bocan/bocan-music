import Foundation
import Persistence

// MARK: - Cue types

/// One transcript cue. `end` is nil when the source format gives no end time.
public struct TranscriptCue: Sendable, Hashable, Identifiable {
    public let id: Int
    public let start: TimeInterval
    public let end: TimeInterval?
    public let speaker: String?
    public let text: String

    public init(id: Int, start: TimeInterval, end: TimeInterval?, speaker: String?, text: String) {
        self.id = id
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
    }
}

/// A parsed transcript: timed cues, or one plain block when there is no timing.
public enum TranscriptContent: Sendable, Hashable {
    case timed([TranscriptCue])
    case plain(String)
}

// MARK: - TranscriptParser

/// Pure, I/O-free transcript parser. Best-effort: a malformed body for any format
/// degrades to `.plain(content)` rather than failing the viewer.
///
/// Lives in `UI` (not `Podcasts`) because it is consumed at view time and `UI`
/// must not import `Podcasts`; it shares only the `TranscriptFormat` discriminator
/// via `Persistence`. The fetch/cache parser-free path lives in `Podcasts`.
enum TranscriptParser {
    static func parse(_ content: String, format: TranscriptFormat) -> TranscriptContent {
        switch format {
        case .vtt:
            self.parseCues(content)

        case .srt:
            self.parseCues(content)

        case .json:
            self.parseJSON(stripBOM(content))

        case .html:
            .plain(self.stripHTML(content))

        case .plain:
            .plain(self.stripBOM(content))
        }
    }

    // MARK: - VTT / SRT (single-pass zero-regex UTF-8 scanner)

    private struct CueBlock {
        let timingStart: Int
        let timingEnd: Int
        let arrowIdx: Int
        let textLines: [(Int, Int)]
        let nextPos: Int
    }

    private static func parseCues(_ content: String) -> TranscriptContent {
        let cues: [TranscriptCue] = content.utf8.withContiguousStorageIfAvailable { buf in
            Self.parseCuesUTF8(buf)
        } ?? {
            let bytes = Array(content.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                Self.parseCuesUTF8(buf)
            }
        }()
        return cues.isEmpty ? .plain(Self.stripBOM(content)) : .timed(cues)
    }

    private static func parseCuesUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> [TranscriptCue] {
        let n = buf.count
        var pos = (n >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF) ? 3 : 0
        var cues: [TranscriptCue] = []
        cues.reserveCapacity(max(16, (n - pos) / 85))
        var cueBytes: [UInt8] = []
        cueBytes.reserveCapacity(256)
        var strippedBytes: [UInt8] = []
        strippedBytes.reserveCapacity(256)

        while pos < n {
            guard let block = Self.collectCueBlock(buf, from: pos) else { break }
            pos = block.nextPos
            guard let cue = Self.buildCue(
                buf,
                id: cues.count,
                block: block,
                cueBytes: &cueBytes,
                strippedBytes: &strippedBytes
            ) else { continue }
            cues.append(cue)
        }
        return cues
    }

    private static func collectCueBlock(_ buf: UnsafeBufferPointer<UInt8>, from start: Int) -> CueBlock? {
        let n = buf.count
        var pos = start
        while pos < n {
            let (firstEnd, afterFirst) = Self.nextLine(buf, from: pos)
            if firstEnd == pos {
                pos = afterFirst
                continue
            }
            var timingStart = -1
            var timingEnd = -1
            var arrowIdx = -1
            var textLines: [(Int, Int)] = []
            textLines.reserveCapacity(4)
            var lineStart = pos
            var lineEnd = firstEnd
            var nextPos = afterFirst

            while true {
                if lineEnd > lineStart {
                    if timingStart < 0 {
                        let arrow = Self.findArrow(buf, start: lineStart, end: lineEnd)
                        if arrow >= 0 {
                            timingStart = lineStart
                            timingEnd = lineEnd
                            arrowIdx = arrow
                        }
                    } else {
                        textLines.append((lineStart, lineEnd))
                    }
                }
                if nextPos >= n {
                    pos = n
                    break
                }
                let (nsEnd, nsNext) = Self.nextLine(buf, from: nextPos)
                if nsEnd == nextPos {
                    pos = nsNext
                    break
                }
                lineStart = nextPos
                lineEnd = nsEnd
                nextPos = nsNext
            }
            if timingStart >= 0, !textLines.isEmpty {
                return CueBlock(timingStart: timingStart, timingEnd: timingEnd, arrowIdx: arrowIdx, textLines: textLines, nextPos: pos)
            }
        }
        return nil
    }

    private static func buildCue(
        _ buf: UnsafeBufferPointer<UInt8>,
        id: Int,
        block: CueBlock,
        cueBytes: inout [UInt8],
        strippedBytes: inout [UInt8]
    ) -> TranscriptCue? {
        let afterArrow = block.arrowIdx + 3
        if Self.findArrow(buf, start: afterArrow, end: block.timingEnd) >= 0 {
            return nil
        }
        guard let start = Self.parseTimestamp(buf, start: block.timingStart, end: block.arrowIdx) else {
            return nil
        }
        let (endStart, endStop) = Self.firstToken(buf, start: afterArrow, end: block.timingEnd)
        let end: TimeInterval? = (endStart < endStop) ? Self.parseTimestamp(buf, start: endStart, end: endStop) : nil

        if block.textLines.count == 1 {
            let (ts, te) = block.textLines[0]
            if !Self.containsByte(buf, byte: 0x3C, start: ts, end: te) {
                let (trimS, trimE) = Self.trimWhitespace(buf, start: ts, end: te)
                return TranscriptCue(id: id, start: start, end: end, speaker: nil, text: Self.makeString(buf, start: trimS, end: trimE))
            }
            let (speaker, text) = Self.extractVoiceAndStrip(buf, start: ts, end: te, scratch: &strippedBytes)
            return TranscriptCue(id: id, start: start, end: end, speaker: speaker, text: text)
        }

        cueBytes.removeAll(keepingCapacity: true)
        var hasAngle = false
        if let base = buf.baseAddress {
            for (idx, line) in block.textLines.enumerated() {
                if idx > 0 {
                    cueBytes.append(0x0A)
                }
                if !hasAngle, Self.containsByte(buf, byte: 0x3C, start: line.0, end: line.1) {
                    hasAngle = true
                }
                cueBytes.append(contentsOf: UnsafeBufferPointer(start: base + line.0, count: line.1 - line.0))
            }
        }
        let (speaker, text): (String?, String) = cueBytes.withUnsafeBufferPointer { cbuf in
            if !hasAngle {
                let (trimS, trimE) = Self.trimWhitespace(cbuf, start: 0, end: cbuf.count)
                return (nil, Self.makeString(cbuf, start: trimS, end: trimE))
            }
            return Self.extractVoiceAndStrip(cbuf, start: 0, end: cbuf.count, scratch: &strippedBytes)
        }
        return TranscriptCue(id: id, start: start, end: end, speaker: speaker, text: text)
    }

    @inline(__always)
    private static func parseTimestamp(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> TimeInterval? {
        let (startIdx, endIdx) = Self.trimWhitespace(buf, start: start, end: end)
        guard startIdx < endIdx else { return nil }
        var total = 0.0
        var i = startIdx
        while i < endIdx {
            var intPart = 0.0
            var sawDigit = false
            while i < endIdx, buf[i] >= 0x30, buf[i] <= 0x39 {
                intPart = intPart * 10.0 + Double(buf[i] - 0x30)
                sawDigit = true
                i += 1
            }
            var fracPart = 0.0
            if i < endIdx, buf[i] == 0x2E || buf[i] == 0x2C {
                i += 1
                var place = 0.1
                while i < endIdx, buf[i] >= 0x30, buf[i] <= 0x39 {
                    fracPart += Double(buf[i] - 0x30) * place
                    place *= 0.1
                    sawDigit = true
                    i += 1
                }
            }
            guard sawDigit else { return nil }
            total = total * 60.0 + (intPart + fracPart)
            if i < endIdx {
                guard buf[i] == 0x3A else { return nil }
                i += 1
            }
        }
        return total
    }

    private static func extractVoiceAndStrip(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        scratch: inout [UInt8]
    ) -> (speaker: String?, text: String) {
        scratch.removeAll(keepingCapacity: true)
        var speaker: String?
        var i = start
        guard let base = buf.baseAddress else { return (nil, "") }
        while i < end {
            if base[i] == 0x3C {
                var j = i + 1
                while j < end, base[j] != 0x3E {
                    j += 1
                }
                if j < end {
                    if speaker == nil, i + 3 < j, base[i + 1] == 0x76, Self.isHorizontalOrVerticalWS(base[i + 2]) {
                        var spStart = i + 3
                        while spStart < j, Self.isHorizontalOrVerticalWS(base[spStart]) {
                            spStart += 1
                        }
                        var spEnd = j
                        while spEnd > spStart, Self.isHorizontalOrVerticalWS(base[spEnd - 1]) {
                            spEnd -= 1
                        }
                        if spStart < spEnd {
                            speaker = Self.makeString(buf, start: spStart, end: spEnd)
                        }
                    }
                    i = j + 1
                    continue
                }
                scratch.append(0x3C)
                i += 1
            } else {
                let runStart = i
                i += 1
                while i < end, base[i] != 0x3C {
                    i += 1
                }
                scratch.append(contentsOf: UnsafeBufferPointer(start: base + runStart, count: i - runStart))
            }
        }
        let text = scratch.withUnsafeBufferPointer { sbuf in
            let (ts, te) = Self.trimWhitespace(sbuf, start: 0, end: sbuf.count)
            return Self.makeString(sbuf, start: ts, end: te)
        }
        return (speaker, text)
    }

    // MARK: - JSON (Podcasting 2.0)

    private static func parseJSON(_ content: String) -> TranscriptContent {
        guard let data = content.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(JSONTranscriptDocument.self, from: data),
              let segments = decoded.segments, !segments.isEmpty else {
            return .plain(content)
        }
        var cues: [TranscriptCue] = []
        cues.reserveCapacity(segments.count)
        for segment in segments {
            let text = (segment.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            cues.append(TranscriptCue(
                id: cues.count,
                start: segment.startTime ?? 0,
                end: segment.endTime,
                speaker: segment.speaker,
                text: text
            ))
        }
        return cues.isEmpty ? .plain(content) : .timed(cues)
    }
}
