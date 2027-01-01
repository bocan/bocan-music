@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AudioEngine

@Suite("SpectralShelf streaming")
struct SpectralShelfStreamingTests {
    private func segment(length: Int, phase: Float) -> [Float] {
        (0 ..< length).map { index in
            let value = sin(Float(index) * 0.017 + phase) * 0.3
            let deterministicNoise = Float((index * 7919) % 1000) / 5000.0
            return value + deterministicNoise
        }
    }

    @Test("StreamingAccumulator matches averagedSpectrumDB across arbitrary chunk boundaries")
    func streamingMatchesBatchSpectrum() throws {
        let segments = [
            self.segment(length: 8192 * 2 + 123, phase: 0.1),
            self.segment(length: 8192 * 3 + 17, phase: 0.7),
            self.segment(length: 25000, phase: 1.3),
        ]
        let sampleRate = 44100.0
        let expected = try #require(SpectralShelf.averagedSpectrumDB(
            segments: segments,
            sampleRate: sampleRate
        ))
        let accumulator = try #require(SpectralShelf.StreamingAccumulator(sampleRate: sampleRate))
        let chunkSizes = [3, 8190, 17, 9000, 8192, 4096, 20000, 1]
        var chunkIndex = 0

        for segment in segments {
            segment.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = 0
                while offset < segment.count {
                    let size = min(chunkSizes[chunkIndex % chunkSizes.count], segment.count - offset)
                    accumulator.appendMono(UnsafeBufferPointer(start: base + offset, count: size))
                    offset += size
                    chunkIndex += 1
                }
            }
            accumulator.finishSegment()
        }

        let actual = try #require(accumulator.finalizeSpectrumDB())
        #expect(actual.count == expected.count)
        let maxDiff = zip(actual, expected).map { abs($0 - $1) }.max() ?? 0
        #expect(maxDiff <= 0.001, "max spectrum difference \(maxDiff) dB")
    }

    @Test("StreamingAccumulator returns nil when every segment is shorter than one frame")
    func streamingRejectsShortSegments() throws {
        let accumulator = try #require(SpectralShelf.StreamingAccumulator(sampleRate: 44100))
        for sample in self.segment(length: 8191, phase: 0) {
            var value = sample
            withUnsafePointer(to: &value) { pointer in
                accumulator.appendMono(UnsafeBufferPointer(start: pointer, count: 1))
            }
        }
        accumulator.finishSegment()
        #expect(accumulator.finalizeSpectrumDB() == nil)
    }

    @Test("Vectorized stereo downmix matches the scalar channel average")
    func stereoDownmixParity() throws {
        let (actual, expected) = try self.downmix(channels: 2, usable: 4096)
        let maxDiff = zip(actual, expected).map { abs($0 - $1) }.max() ?? 0
        #expect(maxDiff <= 0.00001, "max stereo downmix difference \(maxDiff)")
    }

    @Test("Vectorized six-channel downmix matches the scalar channel average")
    func multichannelDownmixParity() throws {
        let (actual, expected) = try self.downmix(channels: 6, usable: 4096)
        let maxDiff = zip(actual, expected).map { abs($0 - $1) }.max() ?? 0
        #expect(maxDiff <= 0.00001, "max multichannel downmix difference \(maxDiff)")
    }

    private func downmix(channels: Int, usable: Int) throws -> (actual: [Float], expected: [Float]) {
        let values: [[Float]] = (0 ..< channels).map { channel in
            (0 ..< usable).map { index in
                sin(Float(index) * 0.013 + Float(channel)) * 0.25 + Float(channel) * 0.03
            }
        }
        var pointers: [UnsafeMutablePointer<Float>] = []
        for channel in values {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: usable)
            for (index, value) in channel.enumerated() {
                pointer[index] = value
            }
            pointers.append(pointer)
        }
        defer { pointers.forEach { $0.deallocate() } }

        var scratch = [Float](repeating: 0, count: usable)
        pointers.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ProvenanceAnalyzer.mixChannelsToMono(
                channelData: base,
                channels: channels,
                usable: usable,
                scratch: &scratch
            )
        }
        let actual = Array(scratch.prefix(usable))
        let expected = (0 ..< usable).map { index in
            var sum: Float = 0
            for channel in 0 ..< channels {
                sum += values[channel][index]
            }
            return sum / Float(channels)
        }
        return (actual, expected)
    }
}
