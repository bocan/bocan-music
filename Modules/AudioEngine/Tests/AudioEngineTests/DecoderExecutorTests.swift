@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AudioEngine

// MARK: - DecoderExecutorTests

/// #739: every decoder of one kind shared a single serial queue, so a
/// ReplayGain or provenance analysis (1.5 s of audio a read) or a stream read
/// waiting on the network sat in front of the playing track's reads. Each
/// decoder now has its own queue: a busy decoder never holds up another.
@Suite("Decoder executors")
struct DecoderExecutorTests {
    @Test("a busy AVFoundation decoder does not hold up another one's read")
    func avFoundationDecodersReadIndependently() async throws {
        let url = try Self.fixtureURL("sine-1s-44100-16-stereo.wav")
        let busy = try AVFoundationDecoder(url: url)
        let playing = try AVFoundationDecoder(url: url)
        try await Self.expectRead(by: playing, whileBusy: busy.executor)
    }

    @Test("a busy FFmpeg decoder does not hold up another one's read")
    func ffmpegDecodersReadIndependently() async throws {
        let url = try Self.fixtureURL("sine-1s-44100-24-stereo.flac")
        let busy = try FFmpegDecoder(url: url)
        let playing = try FFmpegDecoder(url: url)
        try await Self.expectRead(by: playing, whileBusy: busy.executor)
    }

    @Test("a decoder made for analysis reads at utility priority, one for playback at user-initiated")
    func decodersTakeTheirPriority() throws {
        let wav = try Self.fixtureURL("sine-1s-44100-16-stereo.wav")
        let ogg = try Self.fixtureURL("sine-1s-48000-stereo.ogg")
        let avPlayback = try #require(DecoderFactory.make(for: wav) as? AVFoundationDecoder)
        let avAnalysis = try #require(DecoderFactory.make(for: wav, qos: .utility) as? AVFoundationDecoder)
        let ffPlayback = try #require(DecoderFactory.make(for: ogg) as? FFmpegDecoder)
        let ffAnalysis = try #require(DecoderFactory.make(for: ogg, qos: .utility) as? FFmpegDecoder)
        #expect(avPlayback.executor.qos == .userInitiated)
        #expect(avAnalysis.executor.qos == .utility)
        #expect(ffPlayback.executor.qos == .userInitiated)
        #expect(ffAnalysis.executor.qos == .utility)
    }

    // MARK: - Helpers

    /// Hold `busyQueue` and read from `reader`. The read must finish within
    /// 5 s; when it shares the held queue it cannot, and the test fails
    /// instead of hanging, because the timeout lets the queue go.
    private static func expectRead(by reader: any Decoder, whileBusy busyQueue: DispatchSerialQueue) async throws {
        let release = DispatchSemaphore(value: 0)
        busyQueue.async { release.wait() }
        defer { release.signal() }

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: reader.sourceFormat, frameCapacity: 4096))
        let frames = try await withThrowingTaskGroup(of: AVAudioFrameCount?.self) { group in
            group.addTask { try await reader.read(into: buffer) }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                release.signal()
                return nil
            }
            let first = try await group.next()
            group.cancelAll()
            return first.flatMap(\.self)
        }
        let read = try #require(frames, "the read waited behind another decoder's queue")
        #expect(read > 0)
    }

    private static func fixtureURL(_ name: String) throws -> URL {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        return try #require(url, "Missing fixture: \(name)")
    }
}
