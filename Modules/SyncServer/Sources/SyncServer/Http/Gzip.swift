import Compression
import Darwin
import Foundation
import zlib

/// Produces gzip-framed data (RFC 1952) for `Content-Encoding: gzip`. Apple's
/// Compression framework emits raw DEFLATE (RFC 1951); this wraps it with the
/// gzip header, CRC-32, and ISIZE trailer so a standard gzip decoder (the Android
/// client's HTTP stack) accepts it.
enum Gzip {
    /// Returns `data` gzip-compressed, or `nil` if compression failed (the caller
    /// then serves the body uncompressed).
    ///
    /// Writes the 10-byte gzip header, raw DEFLATE stream, and 8-byte trailer
    /// into a single uninitialized allocation (no zero-fill, no second copy).
    static func compress(_ data: Data) -> Data? {
        if data.isEmpty {
            // Header (10) + empty final DEFLATE stored block (2) + CRC (4) + ISIZE (4).
            return Data([
                0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03,
                0x03, 0x00,
                0x00, 0x00, 0x00, 0x00,
                0x00, 0x00, 0x00, 0x00,
            ])
        }

        let headerLen = 10
        let trailerLen = 8
        let maxDeflated = data.count + data.count / 2 + 512
        let allocSize = headerLen + maxDeflated + trailerLen
        guard let rawPtr = malloc(allocSize) else { return nil }
        let dst = rawPtr.assumingMemoryBound(to: UInt8.self)

        let written = data.withUnsafeBytes { sourceBuffer -> Int in
            guard let sourceBase = sourceBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return compression_encode_buffer(
                dst + headerLen,
                maxDeflated,
                sourceBase,
                data.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard written > 0 else {
            free(rawPtr)
            return nil
        }

        // Header: magic (1f 8b), method DEFLATE (08), flags (0), mtime (0),
        // extra flags (0), OS = Unix (03).
        dst[0] = 0x1F
        dst[1] = 0x8B
        dst[2] = 0x08
        dst[3] = 0x00
        dst[4] = 0x00
        dst[5] = 0x00
        dst[6] = 0x00
        dst[7] = 0x00
        dst[8] = 0x00
        dst[9] = 0x03

        // Trailer: CRC-32 of the uncompressed data, then ISIZE (size mod 2^32),
        // both little-endian.
        let trailerOffset = headerLen + written
        Self.writeLittleEndian(Self.crc32(data), to: dst + trailerOffset)
        Self.writeLittleEndian(UInt32(truncatingIfNeeded: data.count), to: dst + trailerOffset + 4)

        let totalSize = trailerOffset + trailerLen
        let finalPtr = realloc(rawPtr, totalSize) ?? rawPtr
        return Data(bytesNoCopy: finalPtr, count: totalSize, deallocator: .free)
    }

    // MARK: - CRC-32 (IEEE 802.3 via system libz)

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw -> UInt32 in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self), !raw.isEmpty else {
                return 0
            }
            var crc: uLong = 0
            var offset = 0
            let total = raw.count
            let maxChunk = Int(UInt32.max)
            while offset < total {
                let chunk = min(total - offset, maxChunk)
                crc = zlib.crc32(crc, base + offset, uInt(chunk))
                offset += chunk
            }
            return UInt32(truncatingIfNeeded: crc)
        }
    }

    @inline(__always)
    private static func writeLittleEndian(_ value: UInt32, to dst: UnsafeMutablePointer<UInt8>) {
        dst[0] = UInt8(value & 0xFF)
        dst[1] = UInt8((value >> 8) & 0xFF)
        dst[2] = UInt8((value >> 16) & 0xFF)
        dst[3] = UInt8((value >> 24) & 0xFF)
    }
}
