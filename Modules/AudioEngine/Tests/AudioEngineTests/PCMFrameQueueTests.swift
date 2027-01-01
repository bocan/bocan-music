@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AudioEngine

@Suite("PCMFrameQueue - circular ring buffer")
struct PCMFrameQueueTests {
    @Test("Preserves sample-exact FIFO order across wraparound, dynamic resize, and removeAll")
    func wraparoundAndResize() throws {
        let format = try PCMBuffers.stereo(sampleRate: 48000)
        let queue = PCMFrameQueue(format: format, initialCapacity: 8)

        var nextWrite = 0
        var nextRead = 0
        func makeRamp(_ count: Int) throws -> AVAudioPCMBuffer {
            let buf = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buf.frameLength = AVAudioFrameCount(count)
            let data = try #require(buf.floatChannelData)
            for i in 0 ..< count {
                let sample = Float(nextWrite + i)
                data[0][i] = sample
                data[1][i] = -sample
            }
            nextWrite += count
            return buf
        }

        // Trigger multiple wraparounds and capacity doublings.
        for pattern in [(5, 3), (6, 4), (17, 5), (40, 29), (3, 19)] {
            try queue.append(makeRamp(pattern.0))
            let expectedCount = nextWrite - nextRead
            #expect(queue.count == expectedCount)
            let takeCount = min(pattern.1, queue.count)
            let taken = try #require(queue.take(takeCount))
            #expect(Int(taken.frameLength) == takeCount)
            let data = try #require(taken.floatChannelData)
            for i in 0 ..< takeCount {
                #expect(data[0][i] == Float(nextRead + i))
                #expect(data[1][i] == Float(-(nextRead + i)))
            }
            nextRead += takeCount
        }

        // Drain remainder cleanly.
        let rem = queue.count
        let tail = try #require(queue.take(rem + 100))
        #expect(Int(tail.frameLength) == rem)
        #expect(queue.isEmpty)
        #expect(queue.take(4) == nil)

        // removeAll drops queued frames in O(1) and keeps queue reusable.
        try queue.append(makeRamp(12))
        queue.removeAll()
        #expect(queue.isEmpty)
        nextRead = nextWrite
        try queue.append(makeRamp(7))
        let after = try #require(queue.take(7))
        #expect(after.floatChannelData?[0][0] == Float(nextRead))
        #expect(after.floatChannelData?[1][6] == Float(-(nextRead + 6)))
    }
}
