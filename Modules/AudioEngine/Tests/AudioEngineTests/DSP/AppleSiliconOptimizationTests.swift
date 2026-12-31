import Accelerate
import AudioEngineKernels
@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AudioEngine

// MARK: - AppleSiliconOptimizationTests

/// Parity and performance verification tests for the Apple Silicon DSP
/// optimizations: RingBuffer 2-segment memcpy + atomics, fused NEON AudioTap
/// analysis, 4-sample lookahead EBUR128, 8-wide NEON CrossfadeMix, and vDSP
/// SpectralShelf dB conversion.
@Suite("Apple Silicon DSP Optimization Parity & Speedup")
struct AppleSiliconOptimizationTests {
    // MARK: - RingBuffer

    @Test("RingBuffer wrap-around parity and 2-segment memcpy speedup vs scalar loop")
    func ringBufferWrapParityAndSpeedup() {
        let capacity = 16384
        let chunkSize = 1500 // prime-ish stride so every few writes wrap around capacity

        var input = [Float](repeating: 0, count: chunkSize)
        for i in 0 ..< chunkSize {
            input[i] = sin(Float(i) * 0.013)
        }
        var output = [Float](repeating: 0, count: chunkSize)

        // Parity check across multiple wrap-arounds.
        let ring = RingBuffer(capacity: capacity)
        input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                for round in 0 ..< 64 {
                    let written = ring.write(src, count: chunkSize)
                    #expect(written == chunkSize)
                    let read = ring.read(dst, count: chunkSize)
                    #expect(read == chunkSize)
                    if round == 63 {
                        for i in 0 ..< chunkSize {
                            #expect(dst[i] == src[i])
                        }
                    }
                }
            }
        }

        #if !DEBUG
            let iterations = 4000
            let scalarMs = Self.measureScalarRingBuffer(
                input: input, output: &output, capacity: capacity, iterations: iterations
            )
            let fastStart = ContinuousClock.now
            input.withUnsafeBufferPointer { src in
                output.withUnsafeMutableBufferPointer { dst in
                    for _ in 0 ..< iterations {
                        ring.write(src, count: chunkSize)
                        ring.read(dst, count: chunkSize)
                    }
                }
            }
            let fastElapsed = ContinuousClock.now - fastStart
            let fastMs = Double(fastElapsed.components.attoseconds) / 1e15 + Double(fastElapsed.components.seconds) * 1000
            let speedup = scalarMs / max(fastMs, 1e-6)
            #expect(
                speedup > 1.1,
                "Expected RingBuffer 2-segment memcpy speedup > 1.1x, got \(speedup)x (scalar=\(scalarMs)ms, fast=\(fastMs)ms)"
            )
        #endif
    }

    private static func measureScalarRingBuffer(
        input: [Float],
        output: inout [Float],
        capacity: Int,
        iterations: Int
    ) -> Double {
        let chunkSize = input.count
        let scalarStorage = UnsafeMutableBufferPointer<Float>.allocate(capacity: capacity)
        defer { scalarStorage.deallocate() }
        scalarStorage.initialize(repeating: 0)
        let mask = capacity - 1
        var sw = 0
        var sr = 0
        let scalarStart = ContinuousClock.now
        input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                for _ in 0 ..< iterations {
                    for i in 0 ..< chunkSize {
                        scalarStorage[(sw + i) & mask] = src[i]
                    }
                    sw = (sw + chunkSize) & mask
                    for i in 0 ..< chunkSize {
                        dst[i] = scalarStorage[(sr + i) & mask]
                    }
                    sr = (sr + chunkSize) & mask
                }
            }
        }
        let elapsed = ContinuousClock.now - scalarStart
        return Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
    }

    // MARK: - Single-pass NEON AudioTap kernel

    @Test("BocanTapAnalyzeStereoF32 matches 4-pass vDSP and is faster")
    func tapAnalyzeStereoParityAndSpeedup() {
        let count = 1024
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for i in 0 ..< count {
            left[i] = sin(Float(i) * 0.07) * 0.8
            right[i] = cos(Float(i) * 0.11) * 0.6
        }

        var monoVDSP = [Float](repeating: 0, count: count)
        var monoNEON = [Float](repeating: 0, count: count)
        var rmsVDSP: Float = 0
        var peakVDSP: Float = 0
        var rmsNEON: Float = 0
        var peakNEON: Float = 0

        // Reference 4-pass vDSP.
        var half: Float = 0.5
        vDSP_vadd(left, 1, right, 1, &monoVDSP, 1, vDSP_Length(count))
        vDSP_vsmul(monoVDSP, 1, &half, &monoVDSP, 1, vDSP_Length(count))
        vDSP_rmsqv(monoVDSP, 1, &rmsVDSP, vDSP_Length(count))
        vDSP_maxmgv(monoVDSP, 1, &peakVDSP, vDSP_Length(count))

        // Fused single-pass NEON.
        BocanTapAnalyzeStereoF32(left, right, &monoNEON, UInt32(count), &rmsNEON, &peakNEON)

        for i in 0 ..< count {
            #expect(abs(monoNEON[i] - monoVDSP[i]) < 1e-6)
        }
        #expect(abs(rmsNEON - rmsVDSP) < 1e-5)
        #expect(abs(peakNEON - peakVDSP) < 1e-6)

        // Timing check across 20,000 callbacks (~7.7 minutes of audio taps).
        #if !DEBUG
            let iters = 20000
            let vdspStart = ContinuousClock.now
            for _ in 0 ..< iters {
                vDSP_vadd(left, 1, right, 1, &monoVDSP, 1, vDSP_Length(count))
                vDSP_vsmul(monoVDSP, 1, &half, &monoVDSP, 1, vDSP_Length(count))
                vDSP_rmsqv(monoVDSP, 1, &rmsVDSP, vDSP_Length(count))
                vDSP_maxmgv(monoVDSP, 1, &peakVDSP, vDSP_Length(count))
            }
            let vdspElapsed = ContinuousClock.now - vdspStart

            let neonStart = ContinuousClock.now
            for _ in 0 ..< iters {
                BocanTapAnalyzeStereoF32(left, right, &monoNEON, UInt32(count), &rmsNEON, &peakNEON)
            }
            let neonElapsed = ContinuousClock.now - neonStart

            let vdspMs = Double(vdspElapsed.components.attoseconds) / 1e15 + Double(vdspElapsed.components.seconds) * 1000
            let neonMs = Double(neonElapsed.components.attoseconds) / 1e15 + Double(neonElapsed.components.seconds) * 1000
            #expect(neonMs < vdspMs, "Expected fused NEON tap (\(neonMs)ms) < 4-pass vDSP (\(vdspMs)ms)")
        #endif
    }

    // MARK: - SpectralShelf vectorized dB conversion

    @Test("SpectralShelf vDSP_vdbcon matches scalar log10 and is faster")
    func spectralShelfVectorizedDBParityAndSpeedup() {
        let binCount = SpectralShelf.binCount
        var power = [Float](repeating: 0, count: binCount)
        for i in 0 ..< binCount {
            power[i] = i % 17 == 0 ? 0.0 : Float(i + 1) * 1e-4
        }
        let floorVal: Float = 1e-20

        // Scalar reference.
        let scalarDB = power.map { 10 * log10(max($0, floorVal)) }

        // Vectorized Accelerate path.
        var clamped = [Float](repeating: 0, count: binCount)
        var floorMut = floorVal
        vDSP_vthr(power, 1, &floorMut, &clamped, 1, vDSP_Length(binCount))
        var vecDB = [Float](repeating: 0, count: binCount)
        var ref: Float = 1.0
        vDSP_vdbcon(clamped, 1, &ref, &vecDB, 1, vDSP_Length(binCount), 0)

        for i in 0 ..< binCount {
            #expect(abs(vecDB[i] - scalarDB[i]) < 1e-4)
        }

        #if !DEBUG
            let iters = 2000
            let scalarStart = ContinuousClock.now
            var sink: Float = 0
            for _ in 0 ..< iters {
                let db = power.map { 10 * log10(max($0, floorVal)) }
                sink += db[0]
            }
            let scalarElapsed = ContinuousClock.now - scalarStart

            let vecStart = ContinuousClock.now
            for _ in 0 ..< iters {
                vDSP_vthr(power, 1, &floorMut, &clamped, 1, vDSP_Length(binCount))
                vDSP_vdbcon(clamped, 1, &ref, &vecDB, 1, vDSP_Length(binCount), 0)
                sink += vecDB[0]
            }
            let vecElapsed = ContinuousClock.now - vecStart
            _ = sink

            let scalarMs = Double(scalarElapsed.components.attoseconds) / 1e15 + Double(scalarElapsed.components.seconds) * 1000
            let vecMs = Double(vecElapsed.components.attoseconds) / 1e15 + Double(vecElapsed.components.seconds) * 1000
            #expect(vecMs < scalarMs, "Expected vDSP_vdbcon (\(vecMs)ms) < scalar log10 (\(scalarMs)ms)")
        #endif
    }

    // MARK: - 4-sample lookahead EBUR128

    @Test("4-sample lookahead EBUR128 matches scalar DF2T reference")
    func ebur128FourSampleLookaheadParity() {
        let sampleRate = 48000.0
        let count = 48000 // 1 second
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for i in 0 ..< count {
            let t = Double(i) / sampleRate
            left[i] = Float(0.5 * sin(2.0 * .pi * 997.0 * t) + 0.25 * sin(2.0 * .pi * 3100.0 * t))
            right[i] = Float(0.4 * cos(2.0 * .pi * 440.0 * t) + 0.2 * sin(2.0 * .pi * 6200.0 * t))
        }

        // 48 kHz pinned coefficients from EBU Tech 3341.
        let b0s1 = 1.53512485958697, b1s1 = -2.69169618940638, b2s1 = 1.19839281085285
        let a1s1 = -1.69065929318241, a2s1 = 0.73248077421585
        let b0s2 = 1.0, b1s2 = -2.0, b2s2 = 1.0
        let a1s2 = -1.99004745483398, a2s2 = 0.99007225036621

        var refSumL = 0.0, refSumR = 0.0, refPeakL: Float = 0, refPeakR: Float = 0
        Self.scalarEBUR128Channel(left, b0s1, b1s1, b2s1, a1s1, a2s1, b0s2, b1s2, b2s2, a1s2, a2s2, &refSumL, &refPeakL)
        Self.scalarEBUR128Channel(right, b0s1, b1s1, b2s1, a1s1, a2s1, b0s2, b1s2, b2s2, a1s2, a2s2, &refSumR, &refPeakR)

        var coeffs = BocanEBUR128Coeffs()
        BocanEBUR128InitCoeffs(&coeffs, b0s1, b1s1, b2s1, a1s1, a2s1, b0s2, b1s2, b2s2, a1s2, a2s2)
        var ns1L = 0.0, ns2L = 0.0, ns1R = 0.0, ns2R = 0.0
        var nt1L = 0.0, nt2L = 0.0, nt1R = 0.0, nt2R = 0.0
        var neonSumL = 0.0, neonSumR = 0.0
        var neonPeakL: Float = 0, neonPeakR: Float = 0
        BocanEBUR128ProcessChunk(
            left,
            right,
            UInt32(count),
            &coeffs,
            &ns1L,
            &ns2L,
            &ns1R,
            &ns2R,
            &nt1L,
            &nt2L,
            &nt1R,
            &nt2R,
            &neonSumL,
            &neonSumR,
            &neonPeakL,
            &neonPeakR
        )

        #expect(abs(neonSumL - refSumL) < 1e-8)
        #expect(abs(neonSumR - refSumR) < 1e-8)
        #expect(neonPeakL == refPeakL)
        #expect(neonPeakR == refPeakR)
    }

    // swiftlint:disable:next function_parameter_count
    private static func scalarEBUR128Channel(
        _ samples: [Float],
        _ b0s1: Double,
        _ b1s1: Double,
        _ b2s1: Double,
        _ a1s1: Double,
        _ a2s1: Double,
        _ b0s2: Double,
        _ b1s2: Double,
        _ b2s2: Double,
        _ a1s2: Double,
        _ a2s2: Double,
        _ sum: inout Double,
        _ peak: inout Float
    ) {
        var s1 = 0.0, s2 = 0.0, t1 = 0.0, t2 = 0.0
        for sample in samples {
            peak = max(peak, abs(sample))
            let val = Double(sample)
            let y1 = b0s1 * val + s1
            s1 = b1s1 * val - a1s1 * y1 + s2
            s2 = b2s1 * val - a2s1 * y1
            let y2 = b0s2 * y1 + t1
            t1 = b1s2 * y1 - a1s2 * y2 + t2
            t2 = b2s2 * y1 - a2s2 * y2
            sum += y2 * y2
        }
    }

    // MARK: - 8-wide NEON CrossfadeMix

    @Test("8-wide NEON CrossfadeMix matches scalar Double trig within 1e-6")
    func crossfadeEightWideParity() {
        let count = 4099 // odd tail to exercise both 8-wide and scalar cleanup
        let length = 44100
        let startFrame = 1234
        var outL = [Float](repeating: 0, count: count)
        var outR = [Float](repeating: 0, count: count)
        var inL = [Float](repeating: 0, count: count)
        var inR = [Float](repeating: 0, count: count)
        for i in 0 ..< count {
            outL[i] = sin(Float(i) * 0.05)
            outR[i] = cos(Float(i) * 0.03)
            inL[i] = sin(Float(i) * 0.09)
            inR[i] = cos(Float(i) * 0.07)
        }
        var dstL = [Float](repeating: 0, count: count)
        var dstR = [Float](repeating: 0, count: count)

        BocanCrossfadeMixStereoF64(outL, outR, inL, inR, &dstL, &dstR, Int64(startFrame), Int64(length), UInt32(count))

        let dt = (Double.pi * 0.5) / Double(length)
        var maxErr: Float = 0
        for i in 0 ..< count {
            let angle = Double(startFrame + i) * dt
            let go = Float(cos(angle))
            let gi = Float(sin(angle))
            let expL = outL[i] * go + inL[i] * gi
            let expR = outR[i] * go + inR[i] * gi
            maxErr = max(maxErr, abs(dstL[i] - expL), abs(dstR[i] - expR))
        }
        #expect(maxErr < 1e-6, "Max crossfade error \(maxErr) exceeded 1e-6")
    }
}
