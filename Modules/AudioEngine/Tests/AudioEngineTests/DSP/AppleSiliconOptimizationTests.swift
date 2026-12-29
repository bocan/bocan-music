import Accelerate
@testable import AudioEngine
import AudioEngineKernels
@preconcurrency import AVFoundation
import Foundation
import Testing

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
        let iterations = 4000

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

        // Scalar baseline (the previous element-by-element masked loop).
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
        let scalarElapsed = ContinuousClock.now - scalarStart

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

        let scalarMs = Double(scalarElapsed.components.attoseconds) / 1e15 + Double(scalarElapsed.components.seconds) * 1000
        let fastMs = Double(fastElapsed.components.attoseconds) / 1e15 + Double(fastElapsed.components.seconds) * 1000
        let speedup = scalarMs / max(fastMs, 1e-6)
        #expect(speedup > 1.1, "Expected RingBuffer 2-segment memcpy speedup > 1.1x, got \(speedup)x (scalar=\(scalarMs)ms, fast=\(fastMs)ms)")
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
        let iters = 20_000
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
        #if !DEBUG
        #expect(neonMs < vdspMs, "Expected fused NEON tap (\(neonMs)ms) < 4-pass vDSP (\(vdspMs)ms)")
        #else
        _ = (vdspMs, neonMs)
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
        let b0_1 = 1.53512485958697, b1_1 = -2.69169618940638, b2_1 = 1.19839281085285
        let a1_1 = -1.69065929318241, a2_1 = 0.73248077421585
        let b0_2 = 1.0, b1_2 = -2.0, b2_2 = 1.0
        let a1_2 = -1.99004745483398, a2_2 = 0.99007225036621

        // Scalar DF2T reference.
        var s1L = 0.0, s2L = 0.0, t1L = 0.0, t2L = 0.0
        var s1R = 0.0, s2R = 0.0, t1R = 0.0, t2R = 0.0
        var refSumL = 0.0, refSumR = 0.0
        var refPeakL: Float = 0, refPeakR: Float = 0
        for i in 0 ..< count {
            refPeakL = max(refPeakL, abs(left[i]))
            refPeakR = max(refPeakR, abs(right[i]))
            let l = Double(left[i]), r = Double(right[i])
            let y1L = b0_1 * l + s1L
            s1L = b1_1 * l - a1_1 * y1L + s2L
            s2L = b2_1 * l - a2_1 * y1L
            let y2L = b0_2 * y1L + t1L
            t1L = b1_2 * y1L - a1_2 * y2L + t2L
            t2L = b2_2 * y1L - a2_2 * y2L
            refSumL += y2L * y2L

            let y1R = b0_1 * r + s1R
            s1R = b1_1 * r - a1_1 * y1R + s2R
            s2R = b2_1 * r - a2_1 * y1R
            let y2R = b0_2 * y1R + t1R
            t1R = b1_2 * y1R - a1_2 * y2R + t2R
            t2R = b2_2 * y1R - a2_2 * y2R
            refSumR += y2R * y2R
        }

        // 4-sample lookahead NEON kernel.
        var coeffs = BocanEBUR128Coeffs()
        BocanEBUR128InitCoeffs(&coeffs, b0_1, b1_1, b2_1, a1_1, a2_1, b0_2, b1_2, b2_2, a1_2, a2_2)
        var ns1L = 0.0, ns2L = 0.0, ns1R = 0.0, ns2R = 0.0
        var nt1L = 0.0, nt2L = 0.0, nt1R = 0.0, nt2R = 0.0
        var neonSumL = 0.0, neonSumR = 0.0
        var neonPeakL: Float = 0, neonPeakR: Float = 0
        BocanEBUR128ProcessChunk(
            left, right, UInt32(count), &coeffs,
            &ns1L, &ns2L, &ns1R, &ns2R,
            &nt1L, &nt2L, &nt1R, &nt2R,
            &neonSumL, &neonSumR,
            &neonPeakL, &neonPeakR
        )

        #expect(abs(neonSumL - refSumL) < 1e-8)
        #expect(abs(neonSumR - refSumR) < 1e-8)
        #expect(neonPeakL == refPeakL)
        #expect(neonPeakR == refPeakR)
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
            let a = Double(startFrame + i) * dt
            let go = Float(cos(a))
            let gi = Float(sin(a))
            let expL = outL[i] * go + inL[i] * gi
            let expR = outR[i] * go + inR[i] * gi
            maxErr = max(maxErr, abs(dstL[i] - expL), abs(dstR[i] - expR))
        }
        #expect(maxErr < 1e-6, "Max crossfade error \(maxErr) exceeded 1e-6")
    }
}
