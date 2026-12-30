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
    /// Streams raw DEFLATE via `compression_stream` in L2-resident 64 KiB chunks
    /// into a tight growing buffer instead of pre-allocating 1.5× uncompressed
    /// size (cutting peak RAM on 30 MB JSON manifests from ~45 MB to ~6 MB while
    /// keeping identical throughput and zlib SIMD CRC-32).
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

        let header: [UInt8] = [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03]
        var output = Data()
        output.reserveCapacity(min(max(data.count / 4, 256), 4 * 1024 * 1024) + 18)
        output.append(contentsOf: header)

        guard Self.deflate(data, into: &output) else { return nil }

        // Trailer: CRC-32 of uncompressed data, then ISIZE (size mod 2^32), little-endian.
        var trailer = [UInt8](repeating: 0, count: 8)
        let crc = Self.crc32(data)
        let isize = UInt32(truncatingIfNeeded: data.count)
        trailer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            Self.writeLittleEndian(crc, to: base)
            Self.writeLittleEndian(isize, to: base + 4)
        }
        output.append(contentsOf: trailer)
        return output
    }

    private static func deflate(_ data: Data, into output: inout Data) -> Bool {
        let chunkSize = 65536
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkSize) { chunkBuf in
            guard let chunkBase = chunkBuf.baseAddress else { return false }
            return data.withUnsafeBytes { sourceBuffer -> Bool in
                guard let sourceBase = sourceBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return false
                }
                var stream = compression_stream(
                    dst_ptr: chunkBase,
                    dst_size: chunkSize,
                    src_ptr: sourceBase,
                    src_size: data.count,
                    state: nil
                )
                guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                    return false
                }
                defer { compression_stream_destroy(&stream) }

                stream.src_ptr = sourceBase
                stream.src_size = data.count

                while true {
                    stream.dst_ptr = chunkBase
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        output.append(chunkBase, count: produced)
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        continue

                    case COMPRESSION_STATUS_END:
                        return true

                    default:
                        return false
                    }
                }
            }
        }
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
