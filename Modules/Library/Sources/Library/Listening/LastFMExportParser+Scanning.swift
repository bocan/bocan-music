import Foundation

// MARK: - LastFMExportParser CSV UTF-8 Cursor

extension LastFMExportParser {
    struct CSVCursor {
        let base: UnsafePointer<UInt8>
        let count: Int
        var pos = 0
        var scratch: [UInt8] = []

        init(base: UnsafePointer<UInt8>, count: Int) {
            self.base = base
            self.count = count
            self.scratch.reserveCapacity(128)
        }

        mutating func skipLineBreaks() {
            while self.pos < self.count, self.base[self.pos] == 0x0A || self.base[self.pos] == 0x0D {
                self.pos += 1
            }
        }

        @inline(__always)
        mutating func scanField(needed: Bool) -> FieldSpan {
            if self.pos >= self.count {
                return FieldSpan(start: self.pos, end: self.pos, usedScratch: false, rowEnded: true)
            }
            if self.base[self.pos] == 0x22 {
                return self.scanQuotedField(needed: needed)
            }
            return self.scanUnquotedField(needed: needed)
        }

        @inline(__always)
        private mutating func scanQuotedField(needed: Bool) -> FieldSpan {
            self.pos += 1
            let contentStart = self.pos
            guard let firstQuote = memchr(self.base + self.pos, 0x22, self.count - self.pos) else {
                self.pos = self.count
                return FieldSpan(start: contentStart, end: self.count, usedScratch: false, rowEnded: true)
            }
            let qIdx = self.base.distance(to: firstQuote.assumingMemoryBound(to: UInt8.self))
            let afterQ = qIdx + 1
            if afterQ >= self.count {
                self.pos = self.count
                return FieldSpan(start: contentStart, end: qIdx, usedScratch: false, rowEnded: true)
            }
            if let rowEnded = self.consumeDelimiter(at: afterQ) {
                return FieldSpan(start: contentStart, end: qIdx, usedScratch: false, rowEnded: rowEnded)
            }
            return self.scanSlowQuoted(contentStart: contentStart, prefixEnd: qIdx, startQuoteIdx: qIdx, needed: needed)
        }

        @inline(__always)
        private mutating func scanUnquotedField(needed: Bool) -> FieldSpan {
            let contentStart = self.pos
            while self.pos < self.count {
                if let rowEnded = self.consumeDelimiter(at: self.pos) {
                    return FieldSpan(
                        start: contentStart,
                        end: self.pos - (rowEnded ? self.lastLineBreakWidth() : 1),
                        usedScratch: false,
                        rowEnded: rowEnded
                    )
                }
                if self.base[self.pos] == 0x22 {
                    return self.scanSlowQuoted(contentStart: contentStart, prefixEnd: self.pos, startQuoteIdx: self.pos + 1, needed: needed)
                }
                self.pos += 1
            }
            return FieldSpan(start: contentStart, end: self.count, usedScratch: false, rowEnded: true)
        }

        private mutating func consumeDelimiter(at idx: Int) -> Bool? {
            let delim = self.base[idx]
            if delim == 0x2C {
                self.pos = idx + 1
                return false
            }
            if delim == 0x0A {
                self.pos = idx + 1
                return true
            }
            if delim == 0x0D {
                self.pos = idx + 1
                if self.pos < self.count, self.base[self.pos] == 0x0A {
                    self.pos += 1
                }
                return true
            }
            return nil
        }

        private func lastLineBreakWidth() -> Int {
            if self.pos >= 2, self.base[self.pos - 2] == 0x0D, self.base[self.pos - 1] == 0x0A {
                return 2
            }
            return 1
        }

        private mutating func scanSlowQuoted(
            contentStart: Int,
            prefixEnd: Int,
            startQuoteIdx: Int,
            needed: Bool
        ) -> FieldSpan {
            if needed {
                self.scratch.removeAll(keepingCapacity: true)
                self.scratch.append(contentsOf: UnsafeBufferPointer(start: self.base + contentStart, count: prefixEnd - contentStart))
            }
            var idx = startQuoteIdx
            var inQuotes = true
            while idx < self.count {
                let byte = self.base[idx]
                if inQuotes {
                    idx = self.stepInQuotes(byte: byte, idx: idx, needed: needed, inQuotes: &inQuotes)
                } else if let rowEnded = self.consumeDelimiter(at: idx) {
                    return FieldSpan(start: 0, end: self.scratch.count, usedScratch: needed, rowEnded: rowEnded)
                } else {
                    if byte == 0x22 {
                        inQuotes = true
                    } else if needed {
                        self.scratch.append(byte)
                    }
                    idx += 1
                }
            }
            self.pos = self.count
            return FieldSpan(start: 0, end: self.scratch.count, usedScratch: needed, rowEnded: true)
        }

        private mutating func stepInQuotes(byte: UInt8, idx: Int, needed: Bool, inQuotes: inout Bool) -> Int {
            if byte == 0x22 {
                if idx + 1 < self.count, self.base[idx + 1] == 0x22 {
                    if needed {
                        self.scratch.append(0x22)
                    }
                    return idx + 2
                }
                inQuotes = false
                return idx + 1
            }
            if needed {
                self.scratch.append(byte)
            }
            return idx + 1
        }

        @inline(__always)
        func decodeField(_ field: FieldSpan) -> String {
            if field.usedScratch {
                return self.scratch.withUnsafeBufferPointer { sb in
                    guard let ptr = sb.baseAddress else { return "" }
                    return Self.decodeTrimmed(ptr, start: 0, end: sb.count)
                }
            }
            return Self.decodeTrimmed(self.base, start: field.start, end: field.end)
        }

        @inline(__always)
        func decodeRawField(_ field: FieldSpan) -> String {
            if field.usedScratch {
                return String(bytes: self.scratch, encoding: .utf8) ?? ""
            }
            return String(bytes: UnsafeBufferPointer(start: self.base + field.start, count: field.end - field.start), encoding: .utf8) ?? ""
        }

        @inline(__always)
        func parsePositiveInt64(_ field: FieldSpan) -> Int64? {
            if field.usedScratch {
                return self.scratch.withUnsafeBufferPointer { sb in
                    guard let ptr = sb.baseAddress else { return nil }
                    return Self.parsePositiveInt64(ptr, start: 0, end: sb.count)
                }
            }
            return Self.parsePositiveInt64(self.base, start: field.start, end: field.end)
        }

        @inline(__always)
        private static func decodeTrimmed(_ ptr: UnsafePointer<UInt8>, start: Int, end: Int) -> String {
            var startIdx = start
            var endIdx = end
            while startIdx < endIdx, ptr[startIdx] == 0x20 || ptr[startIdx] == 0x09 {
                startIdx += 1
            }
            while endIdx > startIdx, ptr[endIdx - 1] == 0x20 || ptr[endIdx - 1] == 0x09 {
                endIdx -= 1
            }
            guard startIdx < endIdx else { return "" }
            let raw = String(bytes: UnsafeBufferPointer(start: ptr + startIdx, count: endIdx - startIdx), encoding: .utf8) ?? ""
            if ptr[startIdx] >= 0x80 || ptr[endIdx - 1] >= 0x80 {
                return raw.trimmingCharacters(in: .whitespaces)
            }
            return raw
        }

        @inline(__always)
        private static func parsePositiveInt64(_ ptr: UnsafePointer<UInt8>, start: Int, end: Int) -> Int64? {
            var startIdx = start
            var endIdx = end
            while startIdx < endIdx, ptr[startIdx] == 0x20 || ptr[startIdx] == 0x09 {
                startIdx += 1
            }
            while endIdx > startIdx, ptr[endIdx - 1] == 0x20 || ptr[endIdx - 1] == 0x09 {
                endIdx -= 1
            }
            guard startIdx < endIdx else { return nil }
            if ptr[startIdx] >= 0x80 || ptr[endIdx - 1] >= 0x80 {
                let str = (String(bytes: UnsafeBufferPointer(start: ptr + startIdx, count: endIdx - startIdx), encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespaces)
                guard let val = Int64(str), val > 0 else { return nil }
                return val
            }
            if ptr[startIdx] == 0x2B {
                startIdx += 1
            }
            return Self.parseDigits(ptr, start: startIdx, end: endIdx)
        }

        @inline(__always)
        private static func parseDigits(_ ptr: UnsafePointer<UInt8>, start: Int, end: Int) -> Int64? {
            guard start < end else { return nil }
            var value: Int64 = 0
            var idx = start
            while idx < end {
                let byte = ptr[idx]
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                let (mul, o1) = value.multipliedReportingOverflow(by: 10)
                if o1 {
                    return nil
                }
                let (sum, o2) = mul.addingReportingOverflow(Int64(byte - 0x30))
                if o2 {
                    return nil
                }
                value = sum
                idx += 1
            }
            return value > 0 ? value : nil
        }
    }
}
