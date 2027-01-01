import Foundation

/// The JSON form of a file's full TagLib property map, as stored in
/// `tracks.extended_tags`. The scanner and the tag editor both write the
/// column, so both encode through here and produce the same bytes.
///
/// NULL in the column means "this file's map was never read". A file read
/// with no tags at all stores `{}`, so the quick scan's one-time backfill
/// (#735) can tell the two apart and does not read a tagless file again on
/// every launch.
enum ExtendedTagsJSON {
    /// Encodes `map` with sorted keys, matching `JSONEncoder` with
    /// `[.sortedKeys]` while avoiding per-track `JSONEncoder` allocation.
    /// An empty map encodes as `{}`.
    static func encode(_ map: [String: [String]]) throws -> String {
        if map.isEmpty {
            return "{}"
        }
        var out: [UInt8] = []
        out.reserveCapacity(map.count * 48)
        out.append(0x7B) // '{'
        let sortedKeys = map.keys.sorted()
        for (ki, key) in sortedKeys.enumerated() {
            if ki > 0 {
                out.append(0x2C)
            } // ','
            Self.appendJSONString(key, to: &out)
            out.append(0x3A) // ':'
            out.append(0x5B) // '['
            if let values = map[key] {
                for (vi, val) in values.enumerated() {
                    if vi > 0 {
                        out.append(0x2C)
                    } // ','
                    Self.appendJSONString(val, to: &out)
                }
            }
            out.append(0x5D) // ']'
        }
        out.append(0x7D) // '}'
        return String(bytes: out, encoding: .utf8) ?? ""
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static func appendJSONString(_ s: String, to out: inout [UInt8]) {
        out.append(0x22) // '"'
        for b in s.utf8 {
            switch b {
            case 0x22:
                out.append(0x5C)
                out.append(0x22) // \"

            case 0x2F:
                out.append(0x5C)
                out.append(0x2F) // \/

            case 0x5C:
                out.append(0x5C)
                out.append(0x5C) // \\

            case 0x08:
                out.append(0x5C)
                out.append(0x62) // \b

            case 0x0C:
                out.append(0x5C)
                out.append(0x66) // \f

            case 0x0A:
                out.append(0x5C)
                out.append(0x6E) // \n

            case 0x0D:
                out.append(0x5C)
                out.append(0x72) // \r

            case 0x09:
                out.append(0x5C)
                out.append(0x74) // \t

            case 0x00 ..< 0x20:
                out.append(0x5C) // \u00XX
                out.append(0x75)
                out.append(0x30)
                out.append(0x30)
                out.append(self.hexDigits[Int(b >> 4)])
                out.append(self.hexDigits[Int(b & 0x0F)])

            default:
                out.append(b)
            }
        }
        out.append(0x22) // '"'
    }
}
