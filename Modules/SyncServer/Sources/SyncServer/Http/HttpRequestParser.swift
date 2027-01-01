import Foundation

/// An incremental, hard-capped HTTP/1.1 request parser. Fed bytes as they arrive
/// from the connection; it enforces the deliberate constraints from
/// sync-protocol.md section 5 so a hand-rolled parser stays safe:
///
/// - request line + headers are capped at 16 KB (`431` past that);
/// - a body is capped at 1 MB (`413` past that);
/// - chunked transfer encoding is rejected (`411`); bodies carry `Content-Length`;
/// - anything malformed is `400`.
///
/// One parser handles one request. On `.request` it returns any trailing bytes as
/// `leftover`; a keep-alive caller feeds those to a fresh parser.
struct HttpRequestParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 1024 * 1024

    private var buffer = Data()

    enum Outcome {
        /// More bytes are needed before a request is complete.
        case incomplete
        /// A complete request, plus any bytes belonging to the next request.
        case request(HttpRequest, leftover: Data)
        /// The request is invalid; send this response and close the connection.
        case failure(HttpResponse)
    }

    mutating func feed(_ data: Data) -> Outcome {
        self.buffer.append(data)
        return self.parse()
    }

    private func parse() -> Outcome {
        let headerLen: Int? = self.buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let n = raw.count
            var i = 3
            while i < n {
                if base[i] == 0x0A,
                   base[i - 1] == 0x0D,
                   base[i - 2] == 0x0A,
                   base[i - 3] == 0x0D {
                    return i - 3
                }
                i += 1
            }
            return nil
        }

        guard let headerCount = headerLen else {
            if self.buffer.count > Self.maxHeaderBytes {
                return .failure(.error(.internal, message: "Header too large", status: 431))
            }
            return .incomplete
        }

        if headerCount > Self.maxHeaderBytes {
            return .failure(.error(.internal, message: "Header too large", status: 431))
        }
        let headerEnd = self.buffer.index(self.buffer.startIndex, offsetBy: headerCount)
        let head: Head
        switch Self.parseHead(self.buffer[self.buffer.startIndex ..< headerEnd]) {
        case let .rejected(response):
            return .failure(response)

        case let .parsed(parsed):
            head = parsed
        }

        let bodyLength: Int
        switch Self.declaredBodyLength(head.headers) {
        case let .rejected(response):
            return .failure(response)

        case let .parsed(count):
            bodyLength = count
        }

        let bodyStart = self.buffer.index(headerEnd, offsetBy: 4)
        let available = self.buffer.distance(from: bodyStart, to: self.buffer.endIndex)
        if available < bodyLength {
            return .incomplete
        }

        let bodyEnd = self.buffer.index(bodyStart, offsetBy: bodyLength)
        let body = bodyLength == 0 ? Data() : self.buffer.subdata(in: bodyStart ..< bodyEnd)
        let leftover = bodyEnd == self.buffer.endIndex ? Data() : self.buffer.subdata(in: bodyEnd ..< self.buffer.endIndex)

        let (path, query) = Self.splitTarget(head.target)
        let request = HttpRequest(method: head.method, path: path, query: query, headers: head.headers, body: body)
        return .request(request, leftover: leftover)
    }

    /// The request line and header fields of one request.
    private struct Head {
        let method: String
        let target: String
        let headers: [String: String]
    }

    /// One parsing step: the value it produced, or the response that rejects
    /// the request.
    private enum Step<Value> {
        case parsed(Value)
        case rejected(HttpResponse)
    }

    /// Parses the bytes before the blank line: the request line, then the
    /// header fields (names lowercased, a repeated name keeps its last value).
    /// Scans UTF-8 bytes directly without allocating intermediate line arrays.
    private static func parseHead(_ headerBytes: Data.SubSequence) -> Step<Head> {
        headerBytes.withUnsafeBytes { raw -> Step<Head> in
            let buf = raw.bindMemory(to: UInt8.self)
            let count = buf.count
            guard count > 0, let base = buf.baseAddress else {
                return .rejected(.error(.internal, message: "Malformed request", status: 400))
            }

            // First line ends at \r\n or end of header block.
            let firstEnd = Self.findCRLF(base, from: 0, end: count)
            let reqLine: (String, String)
            switch Self.parseRequestLine(base, end: firstEnd) {
            case let .parsed(pair):
                reqLine = pair

            case let .rejected(response):
                return .rejected(response)
            }

            var headers: [String: String] = [:]
            headers.reserveCapacity(12)
            var pos = firstEnd + 2
            while pos < count {
                let lineEnd = Self.findCRLF(base, from: pos, end: count)
                if lineEnd > pos {
                    var colon = pos
                    while colon < lineEnd, base[colon] != 0x3A /* : */ {
                        colon += 1
                    }
                    guard colon < lineEnd else {
                        return .rejected(.error(.internal, message: "Malformed header", status: 400))
                    }
                    let (ns, ne) = Self.trimOWS(base, start: pos, end: colon)
                    let (vs, ve) = Self.trimOWS(base, start: colon + 1, end: lineEnd)
                    guard let name = Self.asciiLowercasedString(base, start: ns, end: ne),
                          let value = Self.utf8String(base, start: vs, end: ve) else {
                        return .rejected(.error(.internal, message: "Malformed request", status: 400))
                    }
                    headers[name] = value
                }
                pos = lineEnd + 2
            }
            return .parsed(Head(method: reqLine.0, target: reqLine.1, headers: headers))
        }
    }

    private static func parseRequestLine(_ base: UnsafePointer<UInt8>, end firstEnd: Int) -> Step<(String, String)> {
        var s0 = 0, e0 = 0, s1 = 0, e1 = 0, s2 = 0, e2 = 0
        var tokenCount = 0
        var idx = 0
        while idx < firstEnd {
            while idx < firstEnd, base[idx] == 0x20 {
                idx += 1
            }
            let start = idx
            while idx < firstEnd, base[idx] != 0x20 {
                idx += 1
            }
            guard idx > start else { continue }
            switch tokenCount {
            case 0:
                s0 = start
                e0 = idx

            case 1:
                s1 = start
                e1 = idx

            case 2:
                s2 = start
                e2 = idx

            default:
                return .rejected(.error(.internal, message: "Malformed request line", status: 400))
            }
            tokenCount += 1
        }
        guard tokenCount == 3 else {
            return .rejected(.error(.internal, message: "Malformed request line", status: 400))
        }
        guard let method = Self.asciiUppercasedString(base, start: s0, end: e0),
              let target = Self.utf8String(base, start: s1, end: e1),
              Self.utf8String(base, start: s2, end: e2) != nil else {
            return .rejected(.error(.internal, message: "Malformed request", status: 400))
        }
        return .parsed((method, target))
    }

    @inline(__always)
    private static func findCRLF(_ base: UnsafePointer<UInt8>, from start: Int, end: Int) -> Int {
        var i = start
        while i + 1 < end {
            if base[i] == 0x0D, base[i + 1] == 0x0A {
                return i
            }
            i += 1
        }
        return end
    }

    @inline(__always)
    private static func trimOWS(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> (Int, Int) {
        var lo = start
        var hi = end
        while lo < hi, base[lo] == 0x20 || base[lo] == 0x09 {
            lo += 1
        }
        while hi > lo, base[hi - 1] == 0x20 || base[hi - 1] == 0x09 {
            hi -= 1
        }
        return (lo, hi)
    }

    @inline(__always)
    private static func utf8String(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> String? {
        let len = end - start
        if len == 0 {
            return ""
        }
        return String(bytes: UnsafeBufferPointer(start: base + start, count: len), encoding: .utf8)
    }

    @inline(__always)
    private static func asciiLowercasedString(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> String? {
        let len = end - start
        if len == 0 {
            return ""
        }
        var sawNonASCII = false
        let result = String(unsafeUninitializedCapacity: len) { dst in
            for i in 0 ..< len {
                let b = base[start + i]
                if b >= 0x80 {
                    sawNonASCII = true
                    return 0
                }
                dst[i] = (b >= 0x41 && b <= 0x5A) ? (b + 0x20) : b
            }
            return len
        }
        if sawNonASCII {
            return String(bytes: UnsafeBufferPointer(start: base + start, count: len), encoding: .utf8)?.lowercased()
        }
        return result
    }

    @inline(__always)
    private static func asciiUppercasedString(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> String? {
        let len = end - start
        if len == 0 {
            return ""
        }
        var sawNonASCII = false
        let result = String(unsafeUninitializedCapacity: len) { dst in
            for i in 0 ..< len {
                let b = base[start + i]
                if b >= 0x80 {
                    sawNonASCII = true
                    return 0
                }
                dst[i] = (b >= 0x61 && b <= 0x7A) ? (b - 0x20) : b
            }
            return len
        }
        if sawNonASCII {
            return String(bytes: UnsafeBufferPointer(start: base + start, count: len), encoding: .utf8)?.uppercased()
        }
        return result
    }

    /// The body length the headers declare: 0 with no `Content-Length`.
    /// Chunked transfer encoding is rejected before the length is read.
    private static func declaredBodyLength(_ headers: [String: String]) -> Step<Int> {
        if let encoding = headers["transfer-encoding"], encoding.lowercased().contains("chunked") {
            return .rejected(.error(.internal, message: "Chunked encoding is not supported", status: 411))
        }

        var bodyLength = 0
        if let contentLength = headers["content-length"] {
            guard let count = Int(contentLength), count >= 0 else {
                return .rejected(.error(.internal, message: "Bad Content-Length", status: 400))
            }
            if count > Self.maxBodyBytes {
                return .rejected(.error(.internal, message: "Body too large", status: 413))
            }
            bodyLength = count
        }
        return .parsed(bodyLength)
    }

    private static func splitTarget(_ target: String) -> (path: String, query: [String: String]) {
        let utf8 = target.utf8
        guard let qIndex = utf8.firstIndex(of: 0x3F /* ? */ ) else {
            let path = utf8.contains(0x25) ? (target.removingPercentEncoding ?? target) : target
            return (path, [:])
        }
        let rawPath = target[..<qIndex]
        let path = rawPath.utf8.contains(0x25)
            ? (String(rawPath).removingPercentEncoding ?? String(rawPath))
            : String(rawPath)

        var query: [String: String] = [:]
        var pos = utf8.index(after: qIndex)
        let end = utf8.endIndex
        while pos < end {
            var amp = pos
            while amp < end, utf8[amp] != 0x26 /* & */ {
                amp = utf8.index(after: amp)
            }
            if amp > pos {
                var eq = pos
                while eq < amp, utf8[eq] != 0x3D /* = */ {
                    eq = utf8.index(after: eq)
                }
                let rawKey = target[pos ..< eq]
                let key = rawKey.utf8.contains(0x25)
                    ? (String(rawKey).removingPercentEncoding ?? String(rawKey))
                    : String(rawKey)
                if !key.isEmpty {
                    if eq < amp {
                        let rawVal = target[utf8.index(after: eq) ..< amp]
                        query[key] = rawVal.utf8.contains(0x25)
                            ? (String(rawVal).removingPercentEncoding ?? String(rawVal))
                            : String(rawVal)
                    } else {
                        query[key] = ""
                    }
                }
            }
            if amp == end {
                break
            }
            pos = utf8.index(after: amp)
        }
        return (path, query)
    }
}
