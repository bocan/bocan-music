import Foundation
import Testing
@testable import SyncServer

@Suite("Gzip")
struct GzipTests {
    private func sample() -> Data {
        Data(String(repeating: "{\"key\":\"value\",\"n\":12345}", count: 300).utf8)
    }

    private func pseudoRandomData(count: Int) -> Data {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for _ in 0 ..< count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes.append(UInt8(truncatingIfNeeded: state >> 32))
        }
        return Data(bytes)
    }

    @discardableResult
    private func assertSystemGzipRoundTrips(_ original: Data) throws -> Data {
        let gzipped = try #require(Gzip.compress(original))

        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).gz")
        defer { try? FileManager.default.removeItem(at: file) }
        try gzipped.write(to: file)

        // `gzip -t` validates the magic, CRC-32, ISIZE, and DEFLATE stream; if it
        // passes, any standard gzip decoder (the Android client's) accepts it.
        let test = Process()
        test.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        test.arguments = ["-t", file.path]
        try test.run()
        test.waitUntilExit()
        #expect(test.terminationStatus == 0)

        // Decompress with the system tool and compare to the original.
        let decompress = Process()
        decompress.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        decompress.arguments = ["-dc", file.path]
        let pipe = Pipe()
        decompress.standardOutput = pipe
        try decompress.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        decompress.waitUntilExit()
        #expect(output == original)
        return gzipped
    }

    @Test("output passes the system gzip integrity check and round-trips")
    func systemGzipAccepts() throws {
        try self.assertSystemGzipRoundTrips(self.sample())
    }

    @Test("empty input produces a valid gzip stream")
    func emptyInputRoundTrips() throws {
        let gzipped = try self.assertSystemGzipRoundTrips(Data())
        #expect(gzipped.count == 20)
    }

    @Test("incompressible input spanning multiple 64 KiB output chunks round-trips")
    func multiChunkIncompressibleRoundTrips() throws {
        let original = self.pseudoRandomData(count: 512 * 1024)
        let gzipped = try self.assertSystemGzipRoundTrips(original)
        #expect(gzipped.count > 65536)
        let inflated = try #require(TestGunzip.inflate(gzipped, capacity: original.count))
        #expect(inflated == original)
    }

    @Test("header, trailer, and DEFLATE payload are well-formed")
    func structure() throws {
        let original = self.sample()
        let gzipped = try #require(Gzip.compress(original))

        #expect(Array(gzipped.prefix(3)) == [0x1F, 0x8B, 0x08])

        let inflated = try #require(TestGunzip.inflate(gzipped))
        #expect(inflated == original)

        let trailer = Array(gzipped.suffix(8))
        let crc = UInt32(trailer[0]) | (UInt32(trailer[1]) << 8) | (UInt32(trailer[2]) << 16) | (UInt32(trailer[3]) << 24)
        let isize = UInt32(trailer[4]) | (UInt32(trailer[5]) << 8) | (UInt32(trailer[6]) << 16) | (UInt32(trailer[7]) << 24)
        #expect(crc == Gzip.crc32(original))
        #expect(isize == UInt32(original.count))
    }

    @Test("compressible data gets smaller")
    func shrinks() throws {
        let original = self.sample()
        let gzipped = try #require(Gzip.compress(original))
        #expect(gzipped.count < original.count)
    }

    @Test("CRC-32 matches the known check value for \"123456789\"")
    func crc32CheckValue() {
        // The IEEE CRC-32 check value for the ASCII string "123456789".
        #expect(Gzip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }
}
