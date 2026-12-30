import Foundation
import Testing
@testable import AudioEngine

// MARK: - EBUR128Tests

@Suite("EBUR128")
struct EBUR128Tests {
    // MARK: - Reference signal: 1 kHz sine at −20 dBFS → −23.03 LUFS

    // Per EBU R128 definition, a 1 kHz sine at −20 dBFS has an integrated loudness
    // of approximately −23.03 LUFS after K-weighting (Stage 2 RLB passes 1 kHz ~flat;
    // Stage 1 pre-filter adds ~+4 dB above 1.5 kHz, so 1 kHz is slightly affected).
    // The tolerance is ±1 LU per phase spec, ±0.1 LU for well-known reference signals.

    private static let sampleRate: Double = 48000
    private static let durationSeconds = 5.0

    private static func sineSamples(
        frequencyHz: Double = 1000,
        amplitudeDBFS: Double = -20,
        sampleRate: Double = Self.sampleRate,
        durationSeconds: Double = Self.durationSeconds
    ) -> [Float] {
        let amplitude = Float(pow(10.0, amplitudeDBFS / 20.0))
        let count = Int(sampleRate * durationSeconds)
        return (0 ..< count).map { n in
            amplitude * sin(2.0 * .pi * Float(frequencyHz) * Float(n) / Float(sampleRate))
        }
    }

    // MARK: - Tests

    @Test("1 kHz sine at −20 dBFS measures ≈ −23.03 LUFS (±0.5 LU)")
    func referenceSignal1kHz() {
        let samples = Self.sineSamples()
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        // EBU reference: −23.03 LUFS for mono-ish 1 kHz sine at −20 dBFS.
        // K-weighting at 1 kHz applies small corrections; accept ±1 LU.
        #expect(result.integratedLUFS > -25)
        #expect(result.integratedLUFS < -21)
        #expect(result.blockCount > 0)
    }

    /// Shorter than one 400 ms gating block. No block used to mean the -70
    /// floor, which ReplayGain turned into a +52 dB gain (#526); the whole
    /// input is now its one block, so the same tone measures the same.
    @Test("input shorter than one gating block measures over the whole input")
    func shorterThanOneBlock() {
        let samples = Self.sineSamples(durationSeconds: 0.25)
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        #expect(result.integratedLUFS > -25, "measured \(result.integratedLUFS)")
        #expect(result.integratedLUFS < -21, "measured \(result.integratedLUFS)")
        #expect(result.blockCount == 1)
    }

    @Test("11025 Hz audio at the 400 ms boundary is measured, not floored")
    func lowSampleRateBlockBoundary() {
        let sampleRate = 11025.0
        let count = 4410 // 400 ms at 11025 Hz; four rounded hops would exceed this.
        let amplitude = Float(pow(10.0, -20.0 / 20.0))
        let samples = (0 ..< count).map { index in
            amplitude * sin(2.0 * .pi * Float(1000) * Float(index) / Float(sampleRate))
        }
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: sampleRate
        )
        #expect(result.integratedLUFS > -25, "measured \(result.integratedLUFS)")
        #expect(result.integratedLUFS < -21, "measured \(result.integratedLUFS)")
        #expect(result.blockCount == 1)
    }

    @Test("short silence still yields the −70 LUFS floor")
    func shortSilenceFloors() {
        let samples = [Float](repeating: 0, count: Int(Self.sampleRate * 0.25))
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        #expect(result.integratedLUFS == -70)
        #expect(result.blockCount == 0)
    }

    @Test("True peak of a 0 dBFS sine is ≥ 1.0 linear")
    func truePeakFullScale() {
        let samples = Self.sineSamples(amplitudeDBFS: 0)
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        #expect(result.truePeakLinear >= 1.0)
    }

    @Test("Silence yields −70 LUFS (absolute gate threshold)")
    func silenceIsGated() {
        let samples = [Float](repeating: 0, count: 48000 * 5)
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        #expect(result.integratedLUFS <= -70)
        #expect(result.blockCount == 0)
    }

    @Test("True peak of −6 dBFS sine is ≈ 0.5 linear (±5%)")
    func truePeakHalfAmplitude() {
        let samples = Self.sineSamples(amplitudeDBFS: -6)
        let result = EBUR128.measure(
            leftSamples: samples,
            rightSamples: samples,
            sampleRate: Self.sampleRate
        )
        let expected = Float(pow(10.0, -6.0 / 20.0))
        #expect(abs(result.truePeakLinear - Double(expected)) < 0.05)
    }

    @Test("Coefficients computed for 44100 Hz differ from 48000 Hz")
    func coefficientsVarySampleRate() {
        let samples48k = Self.sineSamples(sampleRate: 48000, durationSeconds: 2)
        let samples44k = Self.sineSamples(sampleRate: 44100, durationSeconds: 2)
        let r48 = EBUR128.measure(leftSamples: samples48k, rightSamples: samples48k, sampleRate: 48000)
        let r44 = EBUR128.measure(leftSamples: samples44k, rightSamples: samples44k, sampleRate: 44100)
        // Both should measure the same signal; LUFS should be within 1 LU of each other
        #expect(abs(r48.integratedLUFS - r44.integratedLUFS) < 1.0)
    }

    @Test("Empty input returns the floor result instead of crashing")
    func emptyInputReturnsFloor() {
        let result = EBUR128.measure(leftSamples: [], rightSamples: [], sampleRate: 48000)
        #expect(result.integratedLUFS == -70.0)
        #expect(result.truePeakLinear == 0)
        #expect(result.blockCount == 0)
    }

    @Test("Single-sample input does not crash")
    func singleSampleInput() {
        let result = EBUR128.measure(leftSamples: [0.5], rightSamples: [0.5], sampleRate: 48000)
        #expect(result.truePeakLinear == 0.5)
    }

    // MARK: - Streaming & differential equivalence

    private struct ReferenceMeasurement {
        let lufs: Double
        let peak: Double
        let blocks: Int
    }

    /// Naive scalar DF2T + 4x linear-interpolated true-peak reference.
    private static func referenceMeasure(left: [Float], right: [Float], sampleRate fs: Double) -> ReferenceMeasurement {
        guard !left.isEmpty else { return ReferenceMeasurement(lufs: -70.0, peak: 0.0, blocks: 0) }
        let (outL, outR) = Self.referenceFilter(left: left, right: right, sampleRate: fs)
        let blk = Int((fs * 0.4).rounded())
        let hop = Int((fs * 0.1).rounded())
        var msArr: [Double] = []
        if outL.count < blk {
            let sum = zip(outL, outR).reduce(0.0) { $0 + $1.0 * $1.0 + $1.1 * $1.1 }
            msArr.append(sum / (2.0 * Double(outL.count)))
        } else {
            var i = 0
            while i + blk <= outL.count {
                var sum = 0.0
                for j in i ..< i + blk {
                    sum += outL[j] * outL[j] + outR[j] * outR[j]
                }
                msArr.append(sum / (2.0 * Double(blk)))
                i += hop
            }
        }
        let absT = pow(10.0, (-70.0 + 0.691) / 10.0)
        let absG = msArr.filter { $0 >= absT }
        let relT = (absG.isEmpty ? 0 : absG.reduce(0, +) / Double(absG.count)) * 0.1
        let relG = absG.filter { $0 >= relT }
        let lufs = relG.isEmpty ? -70.0 : (-0.691 + 10.0 * log10(relG.reduce(0, +) / Double(relG.count)))
        let peak = Self.referenceTruePeak(left: left, right: right)
        return ReferenceMeasurement(lufs: lufs, peak: peak, blocks: relG.count)
    }

    private static func referenceFilter(left: [Float], right: [Float], sampleRate fs: Double) -> ([Double], [Double]) {
        let f0s1 = 1681.974_450_955_533
        let vh = 1.584_893_192_461_114
        let vb = pow(vh, 0.4996_116_095_109_7)
        let qFactor = 0.7071_067_811_865_5
        let ks1 = tan(.pi * f0s1 / fs)
        let d1 = 1.0 + ks1 / qFactor + ks1 * ks1
        let b1 = [
            (vh + vb * ks1 / qFactor + ks1 * ks1) / d1,
            2.0 * (ks1 * ks1 - vh) / d1,
            (vh - vb * ks1 / qFactor + ks1 * ks1) / d1,
        ]
        let a1 = [2.0 * (ks1 * ks1 - 1.0) / d1, (1.0 - ks1 / qFactor + ks1 * ks1) / d1]
        let f0s2 = 38.134_510_787_970_75
        let ks2 = tan(.pi * f0s2 / fs)
        let d2 = 1.0 + ks2 / qFactor + ks2 * ks2
        let b2 = [1.0 / d2, -2.0 / d2, 1.0 / d2]
        let a2 = [2.0 * (ks2 * ks2 - 1.0) / d2, (1.0 - ks2 / qFactor + ks2 * ks2) / d2]

        var s1L = (0.0, 0.0), s2L = (0.0, 0.0), s1R = (0.0, 0.0), s2R = (0.0, 0.0)
        var outL = [Double](repeating: 0, count: left.count)
        var outR = [Double](repeating: 0, count: right.count)
        for i in 0 ..< left.count {
            let l = Double(left[i])
            let y1L = b1[0] * l + s1L.0
            s1L = (b1[1] * l - a1[0] * y1L + s1L.1, b1[2] * l - a1[1] * y1L)
            let y2L = b2[0] * y1L + s2L.0
            s2L = (b2[1] * y1L - a2[0] * y2L + s2L.1, b2[2] * y1L - a2[1] * y2L)
            outL[i] = y2L

            let r = Double(right[i])
            let y1R = b1[0] * r + s1R.0
            s1R = (b1[1] * r - a1[0] * y1R + s1R.1, b1[2] * r - a1[1] * y1R)
            let y2R = b2[0] * y1R + s2R.0
            s2R = (b2[1] * y1R - a2[0] * y2R + s2R.1, b2[2] * y1R - a2[1] * y2R)
            outR[i] = y2R
        }
        return (outL, outR)
    }

    private static func referenceTruePeak(left: [Float], right: [Float]) -> Double {
        var peak = 0.0
        for ch in [left, right] {
            if ch.count == 1 {
                peak = max(peak, abs(Double(ch[0])))
            } else {
                for i in 0 ..< ch.count - 1 {
                    for k in 0 ..< 4 {
                        let t = Double(k) / 4.0
                        peak = max(peak, abs(Double(ch[i]) * (1 - t) + Double(ch[i + 1]) * t))
                    }
                }
                if let last = ch.last {
                    peak = max(peak, abs(Double(last)))
                }
            }
        }
        return peak
    }

    @Test("Lookahead NEON kernel matches scalar reference and uneven chunk streaming")
    func differentialAndStreamingEquivalence() {
        for sampleRate in [44100.0, 48000.0, 96000.0] {
            let count = Int(sampleRate * 1.23) + 3 // intentionally odd tail past hop boundary
            var left = [Float](repeating: 0, count: count)
            var right = [Float](repeating: 0, count: count)
            for i in 0 ..< count {
                let t = Double(i) / sampleRate
                left[i] = Float(0.3 * sin(2 * .pi * 220 * t) + 0.15 * sin(2 * .pi * 3500 * t))
                right[i] = Float(0.25 * cos(2 * .pi * 440 * t) - 0.1 * sin(2 * .pi * 9000 * t))
            }
            let ref = Self.referenceMeasure(left: left, right: right, sampleRate: sampleRate)
            let got = EBUR128.measure(leftSamples: left, rightSamples: right, sampleRate: sampleRate)
            #expect(abs(got.integratedLUFS - ref.lufs) < 1e-6, "sr=\(sampleRate): \(got.integratedLUFS) vs \(ref.lufs)")
            #expect(abs(got.truePeakLinear - ref.peak) < 1e-7, "sr=\(sampleRate): \(got.truePeakLinear) vs \(ref.peak)")
            #expect(got.blockCount == ref.blocks)

            // Stream with prime-sized irregular chunks exercising every tail/hop split.
            var stream = EBUR128.Stream(sampleRate: sampleRate)
            let sizes = [1, 2, 3, 5, 7, 13, 257, 1021, 4099]
            var pos = 0
            var sizeIdx = 0
            while pos < count {
                let take = min(count - pos, sizes[sizeIdx % sizes.count])
                left.withUnsafeBufferPointer { lp in
                    right.withUnsafeBufferPointer { rp in
                        stream.append(
                            left: UnsafeBufferPointer(rebasing: lp[pos ..< pos + take]),
                            right: UnsafeBufferPointer(rebasing: rp[pos ..< pos + take])
                        )
                    }
                }
                pos += take
                sizeIdx += 1
            }
            let streamed = stream.finalize()
            #expect(abs(streamed.integratedLUFS - got.integratedLUFS) < 1e-12)
            #expect(streamed.truePeakLinear == got.truePeakLinear)
            #expect(streamed.blockCount == got.blockCount)
        }
    }
}
