import Foundation
import Testing
@testable import Metadata

// MARK: - LRCParserScanningTests

@Suite("LRCParser — byte scanner edge cases")
struct LRCParserScanningTests {
    @Test("BOM, CRLF, metadata, and non-ASCII text parse correctly")
    func bomCRLFAndUnicodeText() {
        let raw = "\u{FEFF}[ti:Hello]\r\n[00:01.00]你好\r\n[00:02.50]🎵 café\r\n"
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, offsetMS) = doc else {
            Issue.record("Expected .synced")
            return
        }
        #expect(offsetMS == 0)
        #expect(lines.count == 2)
        #expect(abs(lines[0].start - 1.0) < 0.001)
        #expect(lines[0].text == "你好")
        #expect(abs(lines[1].start - 2.5) < 0.001)
        #expect(lines[1].text == "🎵 café")
    }

    @Test("Unicode line separators and vertical breaks split lines")
    func unicodeLineSeparators() {
        let raw = "[00:01.00]First\u{2028}[00:02.00]Second\u{2029}[00:03.00]Third"
            + "\u{0085}[00:04.00]Fourth\u{000B}[00:05.00]Fifth\u{000C}[00:06.00]Sixth"
            + "\r[00:07.00]Seventh"
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, _) = doc else {
            Issue.record("Expected .synced")
            return
        }
        #expect(lines.map(\.text) == ["First", "Second", "Third", "Fourth", "Fifth", "Sixth", "Seventh"])
        #expect(lines.map(\.start) == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test("Metadata and offset tags after timestamps are skipped")
    func metadataAndOffsetAfterTimestamp() {
        let raw = """
        [00:01.00]A
        [ar:Artist]
        [offset: +250 ]
        [length:03:00]
        [00:02.00]B
        """
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, offsetMS) = doc else {
            Issue.record("Expected .synced")
            return
        }
        #expect(offsetMS == 250)
        #expect(lines.map(\.text) == ["A", "B"])
    }

    @Test("Word timings keep leading text and ignore non-timestamp brackets")
    func wordTimingsWithPrefix() {
        let raw = "[00:10.00]Intro <00:11.00>Hello <00:12.00>World"
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, _) = doc, let line = lines.first else {
            Issue.record("Expected .synced with one line")
            return
        }
        #expect(line.text == "Intro Hello World")
        let words = line.words ?? []
        #expect(words.count == 2)
        #expect(words[0].word == "Intro Hello ")
        #expect(abs(words[0].start - 11.0) < 0.001)
        #expect(words[1].word == "World")
        #expect(abs(words[1].start - 12.0) < 0.001)

        let mixed = LRCParser.parseDocument("[00:10.00]A <foo> B<00:11.00> C")
        guard case let .synced(mixedLines, _) = mixed, let mixedLine = mixedLines.first else {
            Issue.record("Expected .synced with one line")
            return
        }
        #expect(mixedLine.text == "A <foo> B C")
        let mixedWords = mixedLine.words ?? []
        #expect(mixedWords.count == 1)
        #expect(mixedWords[0].word == "A <foo> B C")
        #expect(abs(mixedWords[0].start - 11.0) < 0.001)
    }

    @Test("Single-digit minutes and 999-minute timestamps parse")
    func minuteDigitBoundaries() {
        let raw = "[0:01.00]One\n[999:59.99]Long"
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, _) = doc else {
            Issue.record("Expected .synced")
            return
        }
        #expect(lines.count == 2)
        #expect(lines[0].text == "One")
        #expect(abs(lines[0].start - 1.0) < 0.001)
        #expect(lines[1].text == "Long")
        #expect(abs(lines[1].start - (999 * 60 + 59.99)) < 0.001)
    }

    @Test("Legacy parser handles BOM, CRLF, metadata, offset, and sorting")
    func legacyScannerEdgeCases() {
        let raw = "\u{FEFF}[ar:Artist]\r\n[00:02.00]Later\r\n[00:01.00]Earlier\r\n[offset:100]"
        let lines = LRCParser.parse(raw)
        #expect(lines.count == 2)
        #expect(lines[0].text == "Earlier")
        #expect(abs((lines[0].timestamp ?? -1) - 1.0) < 0.001)
        #expect(lines[1].text == "Later")
        #expect(abs((lines[1].timestamp ?? -1) - 2.0) < 0.001)
    }

    @Test("Blank lines and ASCII whitespace are trimmed around lyric text")
    func whitespaceTrimming() {
        let raw = "\n  [00:02.00]  Spaced text  \t\n\n[00:01.00]Second\n"
        let doc = LRCParser.parseDocument(raw)
        guard case let .synced(lines, _) = doc else {
            Issue.record("Expected .synced")
            return
        }
        #expect(lines.map(\.text) == ["Second", "Spaced text"])
    }
}
