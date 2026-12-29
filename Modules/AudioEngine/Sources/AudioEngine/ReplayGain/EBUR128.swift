import Accelerate
import AudioEngineKernels
import Foundation

// MARK: - EBUR128

/// EBU R128 / ITU-R BS.1770-4 loudness measurement.
///
/// Implements:
/// - K-weighting pre-filter (two cascaded biquad stages in Double precision).
/// - Mean-square over 400 ms windows with 75% overlap (100 ms hop), computed
///   in O(1) per block from a sliding sum of 4 consecutive 100 ms hop sums.
/// - Absolute gating threshold: −70 LUFS.
/// - Relative gating threshold: −10 LU below the ungated mean.
/// - Integrated loudness in LUFS.
/// - True-peak estimation equivalent to 4× linear-interpolated oversampling.
///
/// **Mathematical proof for true-peak**:
/// Linear interpolation `f(t) = (1 - t) * a + t * b` for `t in [0, 1]` is a
/// convex combination of adjacent samples `a` and `b`. Because `|.|` is convex
/// (triangle inequality: `|(1 - t) * a + t * b| <= (1 - t) * |a| + t * |b| <= max(|a|, |b|)`),
/// the maximum of `|f(t)|` over every closed segment `[x[i], x[i + 1]]` is
/// attained at an endpoint. Therefore 4× linear-interpolated true-peak is
/// mathematically identical to `max_i |samples[i]|`.
///
/// **K-weighting filter coefficients** are derived from ITU-R BS.1770-4 Annex 1,
/// validated against the EBU Tech Doc 3341 reference implementation (`libebur128`).
///
/// Reference: EBU Tech 3341 (2011 / 2020 update), ITU-R BS.1770-4 (2015).
public struct EBUR128: Sendable {
    // MARK: - Output

    public struct Result: Sendable {
        /// Integrated loudness in LUFS (corrected for K-weighting and gating).
        public let integratedLUFS: Double
        /// True-peak per channel in linear amplitude (≥ 0).
        public let truePeakLinear: Double
        /// Number of valid (non-gated-out) 400 ms blocks used in the final mean.
        public let blockCount: Int
    }

    // MARK: - Streaming measurement (O(1) PCM memory)

    /// Incremental stereo EBU R128 loudness meter.
    ///
    /// Processes arbitrarily long audio streams in O(1) PCM buffer memory,
    /// storing only K-weighting filter state and one `Double` per 100 ms hop
    /// (80 bytes per second of audio).
    public struct Stream: Sendable {
        public let sampleRate: Double
        private let hopSamples: Int
        private let blockSamples: Int
        private var coeffs: BocanEBUR128Coeffs

        // Cascaded DF2T filter states (Stage 1: s1/s2, Stage 2: t1/t2).
        private var s1L: Double = 0
        private var s2L: Double = 0
        private var s1R: Double = 0
        private var s2R: Double = 0
        private var t1L: Double = 0
        private var t2L: Double = 0
        private var t1R: Double = 0
        private var t2R: Double = 0

        private var hopSums: [Double] = []
        private var currentHopSum: Double = 0
        private var currentHopCount: Int = 0
        private var totalSum: Double = 0
        public private(set) var totalSamples: Int = 0
        private var peakL: Float = 0
        private var peakR: Float = 0

        public init(sampleRate: Double) {
            self.sampleRate = sampleRate
            self.hopSamples = max(1, Int((sampleRate * 0.1).rounded()))
            self.blockSamples = max(1, Int((sampleRate * 0.4).rounded()))
            self.coeffs = EBUR128.makeNativeCoeffs(sampleRate: sampleRate)
        }

        /// Hint the expected total frame count to avoid resizing `hopSums`.
        public mutating func reserveCapacity(frames: Int) {
            guard frames > 0 else { return }
            self.hopSums.reserveCapacity(frames / self.hopSamples + 1)
        }

        /// Feed a chunk of stereo PCM samples. `left.count` must equal `right.count`.
        /// For mono audio, pass the same buffer for both `left` and `right`.
        public mutating func append(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>) {
            precondition(left.count == right.count, "Channel buffers must match in length")
            let count = left.count
            guard count > 0, let lb = left.baseAddress, let rb = right.baseAddress else { return }

            var idx = 0
            let hop = self.hopSamples
            while idx < count {
                let take = min(count - idx, hop - self.currentHopCount)
                var sumSqL: Double = 0
                var sumSqR: Double = 0
                BocanEBUR128ProcessChunk(
                    lb.advanced(by: idx),
                    rb.advanced(by: idx),
                    UInt32(take),
                    &self.coeffs,
                    &self.s1L, &self.s2L, &self.s1R, &self.s2R,
                    &self.t1L, &self.t2L, &self.t1R, &self.t2R,
                    &sumSqL, &sumSqR,
                    &self.peakL, &self.peakR
                )
                let pairSum = sumSqL + sumSqR
                self.currentHopSum += pairSum
                self.totalSum += pairSum
                self.currentHopCount += take
                self.totalSamples += take
                idx += take

                if self.currentHopCount == hop {
                    self.hopSums.append(self.currentHopSum)
                    self.currentHopSum = 0
                    self.currentHopCount = 0
                }
            }
        }

        /// Feed a chunk of stereo PCM sample arrays.
        public mutating func append(leftSamples: [Float], rightSamples: [Float]) {
            leftSamples.withUnsafeBufferPointer { lp in
                rightSamples.withUnsafeBufferPointer { rp in
                    self.append(left: lp, right: rp)
                }
            }
        }

        /// Finalize the measurement and compute gated integrated loudness and true peak.
        public func finalize() -> Result {
            guard self.totalSamples > 0 else {
                return Result(integratedLUFS: -70.0, truePeakLinear: 0, blockCount: 0)
            }

            let absoluteThreshold = pow(10.0, (-70.0 + 0.691) / 10.0)
            let peak = Double(max(self.peakL, self.peakR))

            if self.totalSamples < self.blockSamples {
                // Shorter than one gating block. BS.1770 leaves that undefined,
                // and "no block" used to read as the -70 LUFS floor, which
                // ReplayGain turned into a +52 dB track gain for any jingle or
                // sound effect (#526). Measure the whole input as its one block.
                let ms = self.totalSum / (2.0 * Double(self.totalSamples))
                guard ms >= absoluteThreshold else {
                    return Result(integratedLUFS: -70.0, truePeakLinear: peak, blockCount: 0)
                }
                let lufs = -0.691 + 10.0 * log10(ms)
                return Result(integratedLUFS: lufs, truePeakLinear: peak, blockCount: 1)
            }

            // Sliding sum of 4 consecutive 100 ms hops (400 ms block, 75% overlap).
            // Each hop's sum-of-squares was computed once, eliminating the 4×
            // redundant recomputation over overlapping slices.
            let hopCount = self.hopSums.count
            guard hopCount >= 4 else {
                return Result(integratedLUFS: -70.0, truePeakLinear: peak, blockCount: 0)
            }

            let invBlock = 1.0 / (2.0 * Double(self.blockSamples))
            var ungatedSum = 0.0
            var ungatedCount = 0

            // Pass 1: absolute gate (-70 LUFS) using O(1) sliding window sum.
            var windowSum = self.hopSums[0] + self.hopSums[1] + self.hopSums[2] + self.hopSums[3]
            let firstMS = windowSum * invBlock
            if firstMS >= absoluteThreshold {
                ungatedSum += firstMS
                ungatedCount += 1
            }
            for i in 4 ..< hopCount {
                windowSum += self.hopSums[i] - self.hopSums[i - 4]
                let ms = windowSum * invBlock
                if ms >= absoluteThreshold {
                    ungatedSum += ms
                    ungatedCount += 1
                }
            }

            guard ungatedCount > 0 else {
                return Result(integratedLUFS: -70.0, truePeakLinear: peak, blockCount: 0)
            }

            // Pass 2: relative gate (-10 LU below ungated mean).
            let relativeThreshold = (ungatedSum / Double(ungatedCount)) * 0.1
            var relSum = 0.0
            var relCount = 0

            windowSum = self.hopSums[0] + self.hopSums[1] + self.hopSums[2] + self.hopSums[3]
            if firstMS >= absoluteThreshold, firstMS >= relativeThreshold {
                relSum += firstMS
                relCount += 1
            }
            for i in 4 ..< hopCount {
                windowSum += self.hopSums[i] - self.hopSums[i - 4]
                let ms = windowSum * invBlock
                if ms >= absoluteThreshold, ms >= relativeThreshold {
                    relSum += ms
                    relCount += 1
                }
            }

            guard relCount > 0 else {
                return Result(integratedLUFS: -70.0, truePeakLinear: peak, blockCount: 0)
            }
            let lufs = -0.691 + 10.0 * log10(relSum / Double(relCount))
            return Result(integratedLUFS: lufs, truePeakLinear: peak, blockCount: relCount)
        }
    }

    // MARK: - K-weighting coefficients

    /// Compute K-weighting biquad coefficients for a given sample rate and
    /// precompute the 2-sample state-space lookahead matrices.
    ///
    /// Two cascaded stages:
    /// - Stage 1: pre-filter (high-shelf, head diffraction effect, ~+4 dB above 1.5 kHz).
    /// - Stage 2: RLB-weighting (high-pass, Butterworth 2nd order, ~38 Hz).
    ///
    /// Coefficients at 48 kHz (pinned from libebur128 / EBU Tech 3341):
    ///
    /// | Stage | b0            | b1            | b2           | a1            | a2           |
    /// |-------|---------------|---------------|--------------|---------------|--------------|
    /// |   1   | +1.53512486   | -2.69169619   | +1.19839281  | -1.69065929   | +0.73248077  |
    /// |   2   | +1.0          | -2.0          | +1.0         | -1.99004745   | +0.99007225  |
    private static func makeNativeCoeffs(sampleRate fs: Double) -> BocanEBUR128Coeffs {
        // Stage 1: high-shelf at f0 = 1681.97 Hz, gain Vh = 1.584893, Q = 0.7071
        let f0s1 = 1681.974_450_955_533
        let vh = 1.584_893_192_461_114 // 10^(3.999_843_853_973_347 / 20)
        let vb = pow(vh, 0.4996_116_095_109_7)
        let w0s1 = 2.0 * .pi * f0s1 / fs
        let ks1 = tan(w0s1 / 2.0)
        let as1Denom = 1.0 + ks1 / 0.7071_067_811_865_5 + ks1 * ks1
        let b0s1 = (vh + vb * ks1 / 0.7071_067_811_865_5 + ks1 * ks1) / as1Denom
        let b1s1 = 2.0 * (ks1 * ks1 - vh) / as1Denom
        let b2s1 = (vh - vb * ks1 / 0.7071_067_811_865_5 + ks1 * ks1) / as1Denom
        let a1s1 = 2.0 * (ks1 * ks1 - 1.0) / as1Denom
        let a2s1 = (1.0 - ks1 / 0.7071_067_811_865_5 + ks1 * ks1) / as1Denom

        // Stage 2: Butterworth high-pass at f0 = 38.13 Hz
        let f0s2 = 38.134_510_787_970_75
        let w0s2 = 2.0 * .pi * f0s2 / fs
        let ks2 = tan(w0s2 / 2.0)
        let as2Denom = 1.0 + ks2 / 0.7071_067_811_865_5 + ks2 * ks2
        let b0s2 = 1.0 / as2Denom
        let b1s2 = -2.0 / as2Denom
        let b2s2 = 1.0 / as2Denom
        let a1s2 = 2.0 * (ks2 * ks2 - 1.0) / as2Denom
        let a2s2 = (1.0 - ks2 / 0.7071_067_811_865_5 + ks2 * ks2) / as2Denom

        var native = BocanEBUR128Coeffs()
        BocanEBUR128InitCoeffs(
            &native,
            b0s1, b1s1, b2s1, a1s1, a2s1,
            b0s2, b1s2, b2s2, a1s2, a2s2
        )
        return native
    }

    // MARK: - Public API

    /// Measure loudness of stereo PCM samples.
    ///
    /// - Parameters:
    ///   - leftSamples:  Float32 array for the left channel.
    ///   - rightSamples: Float32 array for the right channel (must be the same length).
    ///   - sampleRate:   Audio sample rate in Hz.
    /// - Returns: `EBUR128.Result` with integrated LUFS, true-peak, and block count.
    public static func measure(
        leftSamples: [Float],
        rightSamples: [Float],
        sampleRate: Double
    ) -> Result {
        precondition(leftSamples.count == rightSamples.count, "Channel arrays must match in length")
        guard !leftSamples.isEmpty else {
            return Result(integratedLUFS: -70.0, truePeakLinear: 0, blockCount: 0)
        }
        var stream = Stream(sampleRate: sampleRate)
        stream.reserveCapacity(frames: leftSamples.count)
        stream.append(leftSamples: leftSamples, rightSamples: rightSamples)
        return stream.finalize()
    }
}
