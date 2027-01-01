// @preconcurrency: AVAudioFormat/AVAudioPCMBuffer lack Sendable; a queue
// belongs to one PumpSource and is only touched on its pump's executor.
// Remove once AVFoundation adopts Sendable annotations (FB13119463).
@preconcurrency import AVFoundation
import Foundation

// MARK: - PCMFrameQueue

/// Output-format frames that a source has converted but the pump has not yet
/// scheduled (ADR-095, slice 2b).
///
/// A decoder read gives a buffer of whatever length the converter produced.
/// A crossfade needs frame-exact cuts: the last unmixed buffer ends on the
/// boundary frame, and each mixed buffer takes the same number of frames from
/// both tracks. The queue holds the converted frames so the pump can take
/// exactly as many as it needs and keep the rest for the next buffer.
///
/// Backed by a power-of-two per-channel circular ring buffer so `append` is
/// amortized O(frames), `take` is O(taken) with zero element shifting, and
/// `removeAll` is O(1).
///
/// Non-interleaved Float32 only, which is the canonical output format.
final class PCMFrameQueue {
    let format: AVAudioFormat
    private var channels: [UnsafeMutablePointer<Float>]
    private var capacity: Int
    private var head = 0
    private(set) var count = 0
    var isEmpty: Bool {
        // swiftlint:disable:next empty_count
        self.count == 0
    }

    init(format: AVAudioFormat, initialCapacity: Int = 8192) {
        self.format = format
        var cap = 1
        while cap < max(1, initialCapacity) {
            cap <<= 1
        }
        self.capacity = cap
        let channelCount = Int(format.channelCount)
        self.channels = (0 ..< channelCount).map { _ in
            let ptr = UnsafeMutablePointer<Float>.allocate(capacity: cap)
            ptr.initialize(repeating: 0, count: cap)
            return ptr
        }
    }

    deinit {
        for ptr in self.channels {
            ptr.deallocate()
        }
    }

    /// Add every frame of `buffer` to the back of the queue.
    func append(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.format == self.format, !buffer.format.isInterleaved,
              let data = buffer.floatChannelData else {
            throw AudioEngineError.crossfadeBufferMismatch(
                reason: "queued buffer is \(buffer.format), queue holds \(self.format)"
            )
        }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }

        self.ensureCapacity(forAdditional: frames)
        let mask = self.capacity - 1
        let tail = (self.head + self.count) & mask
        let firstSpan = min(frames, self.capacity - tail)
        let secondSpan = frames - firstSpan

        for channel in self.channels.indices {
            let dst = self.channels[channel]
            let src = data[channel]
            dst.advanced(by: tail).update(from: src, count: firstSpan)
            if secondSpan > 0 {
                dst.update(from: src.advanced(by: firstSpan), count: secondSpan)
            }
        }
        self.count += frames
    }

    /// Remove up to `frames` frames from the front of the queue and return
    /// them as a new buffer. `nil` when the queue is empty or `frames` is not
    /// positive.
    func take(_ frames: Int) -> AVAudioPCMBuffer? {
        let taken = min(frames, self.count)
        guard taken > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(taken)),
              let data = buffer.floatChannelData else { return nil }

        let firstSpan = min(taken, self.capacity - self.head)
        let secondSpan = taken - firstSpan
        for channel in self.channels.indices {
            let src = self.channels[channel]
            let dst = data[channel]
            dst.update(from: src.advanced(by: self.head), count: firstSpan)
            if secondSpan > 0 {
                dst.advanced(by: firstSpan).update(from: src, count: secondSpan)
            }
        }
        self.head = (self.head + taken) & (self.capacity - 1)
        self.count -= taken
        buffer.frameLength = AVAudioFrameCount(taken)
        return buffer
    }

    /// Drop every queued frame in O(1) while retaining allocated capacity.
    func removeAll() {
        self.head = 0
        self.count = 0
    }

    // MARK: - Private

    private func ensureCapacity(forAdditional additional: Int) {
        let needed = self.count + additional
        guard needed > self.capacity else { return }

        var newCapacity = self.capacity
        while newCapacity < needed {
            newCapacity <<= 1
        }
        let firstSpan = min(self.count, self.capacity - self.head)
        let secondSpan = self.count - firstSpan

        for channel in self.channels.indices {
            let newPtr = UnsafeMutablePointer<Float>.allocate(capacity: newCapacity)
            let oldPtr = self.channels[channel]
            if firstSpan > 0 {
                newPtr.update(from: oldPtr.advanced(by: self.head), count: firstSpan)
            }
            if secondSpan > 0 {
                newPtr.advanced(by: firstSpan).update(from: oldPtr, count: secondSpan)
            }
            oldPtr.deallocate()
            self.channels[channel] = newPtr
        }
        self.capacity = newCapacity
        self.head = 0
    }
}
