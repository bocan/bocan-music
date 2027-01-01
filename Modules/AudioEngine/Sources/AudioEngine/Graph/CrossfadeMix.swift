import Accelerate
import AudioEngineKernels

// @preconcurrency: AVAudioPCMBuffer lacks Sendable; the caller owns every buffer
// it passes in for the duration of the call.
// Remove once AVFoundation adopts Sendable annotations (FB13119463).
@preconcurrency import AVFoundation
import Foundation

// MARK: - CrossfadeMix

/// Equal-power mixing of an outgoing and an incoming track during a crossfade
/// (ADR-095). Pure: no graph, no actors, no state. The buffer pump calls it once
/// per scheduled buffer while an overlap is running.
///
/// Both tracks are already in the canonical output format when they arrive
/// here (each pump source has its own `FormatConverter`), so the mix is a
/// per-channel multiply-add and never resamples.
///
/// Public only for the overlap-length rule, which `Playback` checks before it
/// arms a boundary; the mixing itself stays internal.
public enum CrossfadeMix {
    /// The shortest overlap worth mixing. A boundary whose overlap would be
    /// shorter is gapless instead (ADR-095, "Overlap length").
    public static let minimumOverlapSeconds: TimeInterval = 1.0

    /// The overlap for a boundary: `min(setting, outgoing / 2, incoming / 2)`
    /// seconds, so neither track spends more than half its length fading.
    /// `nil` when that is shorter than `minimumOverlapSeconds`, or when any
    /// input is not finite (a corrupt or live-stream duration), which makes
    /// the boundary gapless.
    public static func overlapSeconds(
        setting: TimeInterval,
        outgoing: TimeInterval,
        incoming: TimeInterval
    ) -> TimeInterval? {
        guard setting.isFinite, outgoing.isFinite, incoming.isFinite else { return nil }
        let length = min(setting, outgoing / 2, incoming / 2)
        return length >= self.minimumOverlapSeconds ? length : nil
    }

    /// The equal-power gain pair for overlap frame `frame` of an overlap
    /// `length` frames long: `cos` for the outgoing track, `sin` for the
    /// incoming one, so `outgoing² + incoming² == 1` on every frame.
    ///
    /// Outside the overlap the pair is clamped: at or before frame 0 it is
    /// `(1, 0)` (all outgoing), at or after `length` it is `(0, 1)` (all
    /// incoming). A non-positive `length` has no overlap at all, so it is
    /// `(0, 1)` for every frame.
    static func gains(atFrame frame: Int, of length: Int) -> (outgoing: Float, incoming: Float) {
        guard length > 0, frame < length else { return (0, 1) }
        guard frame > 0 else { return (1, 0) }
        let angle = Double(frame) / Double(length) * Double.pi / 2
        return (Float(cos(angle)), Float(sin(angle)))
    }

    /// Mix `outgoing` and `incoming` into `output`:
    /// `output[i] = outgoing[i] * gOut(startFrame + i) + incoming[i] * gIn(startFrame + i)`
    /// for every channel, where the gains follow the equal-power curve of
    /// `gains(atFrame:of:)`.
    ///
    /// Zero heap allocations: the stereo fast path executes a 4-lane NEON
    /// Double complex-phasor recurrence (`BocanCrossfadeMixStereoF64`)
    /// re-anchored every 256 frames (max error ~1e-7 vs scalar trig).
    ///
    /// - Throws: `AudioEngineError.crossfadeBufferMismatch` when the buffers
    ///   do not share one non-interleaved Float32 format, or when `output`
    ///   cannot hold `incoming.frameLength` frames.
    static func mix(
        outgoing: AVAudioPCMBuffer?,
        incoming: AVAudioPCMBuffer,
        into output: AVAudioPCMBuffer,
        startFrame: Int,
        length: Int
    ) throws {
        try self.validate(outgoing: outgoing, incoming: incoming, output: output)

        let frames = Int(incoming.frameLength)
        output.frameLength = incoming.frameLength
        guard frames > 0 else { return }

        guard let incomingData = incoming.floatChannelData,
              let outputData = output.floatChannelData else {
            throw AudioEngineError.crossfadeBufferMismatch(reason: "a buffer has no float channel data")
        }
        let outgoingData = outgoing?.floatChannelData
        let outgoingFrames = outgoingData == nil ? 0 : min(Int(outgoing?.frameLength ?? 0), frames)
        let channels = Int(incoming.format.channelCount)

        // Degenerate or past-end overlap: all incoming (exact pass-through).
        if length <= 0 || startFrame >= length {
            for channel in 0 ..< channels {
                outputData[channel].update(from: incomingData[channel], count: frames)
            }
            return
        }

        // Fast path for stereo (non-interleaved Float32, zero heap allocations).
        if channels == 2 {
            Self.mixStereo(
                outgoing: outgoingData,
                outgoingFrames: outgoingFrames,
                incoming: incomingData,
                output: outputData,
                frames: frames,
                startFrame: startFrame,
                length: length
            )
            return
        }

        Self.mixGeneral(
            outgoing: outgoingData,
            outgoingFrames: outgoingFrames,
            incoming: incomingData,
            output: outputData,
            channels: channels,
            frames: frames,
            startFrame: startFrame,
            length: length
        )
    }

    // MARK: - Private

    // swiftlint:disable:next function_parameter_count
    private static func mixStereo(
        outgoing outgoingData: UnsafePointer<UnsafeMutablePointer<Float>>?,
        outgoingFrames: Int,
        incoming incomingData: UnsafePointer<UnsafeMutablePointer<Float>>,
        output outputData: UnsafePointer<UnsafeMutablePointer<Float>>,
        frames: Int,
        startFrame: Int,
        length: Int
    ) {
        var idx = 0
        if startFrame <= 0 {
            let preCount = min(frames, 1 - startFrame)
            let both = min(preCount, outgoingFrames)
            if let outgoingData, both > 0 {
                outputData[0].update(from: outgoingData[0], count: both)
                outputData[1].update(from: outgoingData[1], count: both)
            }
            if both < preCount {
                outputData[0].advanced(by: both).initialize(repeating: 0, count: preCount - both)
                outputData[1].advanced(by: both).initialize(repeating: 0, count: preCount - both)
            }
            idx = preCount
        }
        let fadeEnd = min(frames, length - startFrame)
        if fadeEnd > idx {
            let bothEnd = min(fadeEnd, outgoingFrames)
            if let outgoingData, bothEnd > idx {
                BocanCrossfadeMixStereoF64(
                    outgoingData[0].advanced(by: idx),
                    outgoingData[1].advanced(by: idx),
                    incomingData[0].advanced(by: idx),
                    incomingData[1].advanced(by: idx),
                    outputData[0].advanced(by: idx),
                    outputData[1].advanced(by: idx),
                    Int64(startFrame + idx),
                    Int64(length),
                    UInt32(bothEnd - idx)
                )
                idx = bothEnd
            }
            if fadeEnd > idx {
                BocanCrossfadeFadeInStereoF64(
                    incomingData[0].advanced(by: idx),
                    incomingData[1].advanced(by: idx),
                    outputData[0].advanced(by: idx),
                    outputData[1].advanced(by: idx),
                    Int64(startFrame + idx),
                    Int64(length),
                    UInt32(fadeEnd - idx)
                )
                idx = fadeEnd
            }
        }
        if idx < frames {
            let rem = frames - idx
            outputData[0].advanced(by: idx).update(from: incomingData[0].advanced(by: idx), count: rem)
            outputData[1].advanced(by: idx).update(from: incomingData[1].advanced(by: idx), count: rem)
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func mixGeneral(
        outgoing outgoingData: UnsafePointer<UnsafeMutablePointer<Float>>?,
        outgoingFrames: Int,
        incoming incomingData: UnsafePointer<UnsafeMutablePointer<Float>>,
        output outputData: UnsafePointer<UnsafeMutablePointer<Float>>,
        channels: Int,
        frames: Int,
        startFrame: Int,
        length: Int
    ) {
        let chunkSize = 256
        withUnsafeTemporaryAllocation(of: Float.self, capacity: chunkSize * 3) { tmp in
            guard let gOut = tmp.baseAddress else { return }
            let gIn = gOut.advanced(by: chunkSize)
            let angles = gIn.advanced(by: chunkSize)
            let dt = Float((Double.pi * 0.5) / Double(length))
            var idx = 0
            while idx < frames {
                let count = min(chunkSize, frames - idx)
                let baseFrame = startFrame + idx
                if baseFrame >= length {
                    let rem = frames - idx
                    for channel in 0 ..< channels {
                        outputData[channel].advanced(by: idx).update(from: incomingData[channel].advanced(by: idx), count: rem)
                    }
                    break
                }
                Self.fillGainChunk(gOut: gOut, gIn: gIn, angles: angles, baseFrame: baseFrame, count: count, length: length, dt: dt)
                Self.applyGainChunk(
                    outgoing: outgoingData,
                    outgoingFrames: outgoingFrames,
                    incoming: incomingData,
                    output: outputData,
                    channels: channels,
                    idx: idx,
                    count: count,
                    gOut: gOut,
                    gIn: gIn
                )
                idx += count
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func fillGainChunk(
        gOut: UnsafeMutablePointer<Float>,
        gIn: UnsafeMutablePointer<Float>,
        angles: UnsafeMutablePointer<Float>,
        baseFrame: Int,
        count: Int,
        length: Int,
        dt: Float
    ) {
        if baseFrame > 0, baseFrame + count <= length {
            var startAngle = Float(baseFrame) * dt
            var step = dt
            vDSP_vramp(&startAngle, &step, angles, 1, vDSP_Length(count))
            var n = Int32(count)
            vvcosf(gOut, angles, &n)
            vvsinf(gIn, angles, &n)
        } else {
            for offset in 0 ..< count {
                let pair = self.gains(atFrame: baseFrame + offset, of: length)
                gOut[offset] = pair.outgoing
                gIn[offset] = pair.incoming
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func applyGainChunk(
        outgoing outgoingData: UnsafePointer<UnsafeMutablePointer<Float>>?,
        outgoingFrames: Int,
        incoming incomingData: UnsafePointer<UnsafeMutablePointer<Float>>,
        output outputData: UnsafePointer<UnsafeMutablePointer<Float>>,
        channels: Int,
        idx: Int,
        count: Int,
        gOut: UnsafeMutablePointer<Float>,
        gIn: UnsafeMutablePointer<Float>
    ) {
        for channel in 0 ..< channels {
            let dst = outputData[channel].advanced(by: idx)
            let inc = incomingData[channel].advanced(by: idx)
            if let outgoingData, idx < outgoingFrames {
                let both = min(count, outgoingFrames - idx)
                vDSP_vmul(outgoingData[channel].advanced(by: idx), 1, gOut, 1, dst, 1, vDSP_Length(both))
                vDSP_vma(inc, 1, gIn, 1, dst, 1, dst, 1, vDSP_Length(both))
                if both < count {
                    vDSP_vmul(inc.advanced(by: both), 1, gIn.advanced(by: both), 1, dst.advanced(by: both), 1, vDSP_Length(count - both))
                }
            } else {
                vDSP_vmul(inc, 1, gIn, 1, dst, 1, vDSP_Length(count))
            }
        }
    }

    private static func validate(
        outgoing: AVAudioPCMBuffer?,
        incoming: AVAudioPCMBuffer,
        output: AVAudioPCMBuffer
    ) throws {
        let format = incoming.format
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw AudioEngineError.crossfadeBufferMismatch(
                reason: "incoming format is not non-interleaved Float32: \(format)"
            )
        }
        guard output.format == format else {
            throw AudioEngineError.crossfadeBufferMismatch(
                reason: "output format \(output.format) differs from incoming \(format)"
            )
        }
        if let outgoing, outgoing.format != format {
            throw AudioEngineError.crossfadeBufferMismatch(
                reason: "outgoing format \(outgoing.format) differs from incoming \(format)"
            )
        }
        guard output.frameCapacity >= incoming.frameLength else {
            throw AudioEngineError.crossfadeBufferMismatch(
                reason: "output holds \(output.frameCapacity) frames, incoming has \(incoming.frameLength)"
            )
        }
    }
}
