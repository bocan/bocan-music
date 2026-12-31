#import <AudioToolbox/AudioToolbox.h>

// The render blocks of the custom audio units, in Objective-C.
//
// A render block runs on the real-time audio thread on every cycle. A Swift
// closure there allocates: the bridge from the block Core Audio passes to a
// Swift closure boxes the pull-input block once per cycle in every build, and
// an unoptimized build adds an allocation per sample and runtime metadata
// lookups. A block written here does none of that in any build configuration.
//
// Each class owns its render state and overrides `internalRenderBlock`. The
// override must stay in Objective-C: a Swift override that returned one of
// these blocks would wrap it in a Swift closure and put the bridge back.
// The Swift subclasses in `AudioEngine/DSP` add the buses, the parameter tree
// and the registration, and write parameters through `renderState`.

NS_ASSUME_NONNULL_BEGIN

/// Render-thread state of the stereo-width unit.
typedef struct {
    /// Side-signal multiplier: 1 leaves the signal unchanged.
    float width;
} BocanStereoExpanderState;

/// Render-thread state of the crossfeed unit.
typedef struct {
    /// Crossfeed amount, 0 (off) to 1.
    float amount;
    /// First-order low-pass coefficient; depends on the sample rate.
    float lpAlpha;
    /// Low-pass state of the left channel, which feeds the right output.
    float stateL;
    /// Low-pass state of the right channel, which feeds the left output.
    float stateR;
} BocanCrossfeedState;

/// Mid/side stereo width: `M = (L + R) / 2`, `S = (L - R) / 2 * width`.
@interface BocanStereoExpanderKernelUnit : AUAudioUnit
/// Written from the parameter thread, read on the render thread. An aligned
/// 4-byte float is in effect atomic on arm64.
@property(nonatomic, readonly) BocanStereoExpanderState *renderState;
@end

/// Bauer crossfeed: each output gets the low-passed opposite input at
/// `amount * 0.333`.
@interface BocanCrossfeedKernelUnit : AUAudioUnit
@property(nonatomic, readonly) BocanCrossfeedState *renderState;
@end

// MARK: - Vectorized DSP compute kernels

/// Precomputed K-weighting 2-stage biquad coefficients and 4-sample state-space
/// lookahead matrices for `BocanEBUR128ProcessChunk`.
typedef struct {
    double b0_1, b1_1, b2_1, a1_1, a2_1;
    double b0_2, b1_2, b2_2, a1_2, a2_2;
    double g1_1, g2_1, h1_0, h1_1, q1_0, q1_1, p1_0, p1_1;
    double a1_00;
    double a12_00, a12_01, a12_10, a12_11;
    double a13_00, a13_01, a13_10, a13_11;
    double a14_00, a14_01, a14_10, a14_11;
    double g1_2, g2_2, h2_0, h2_1, q2_0, q2_1, p2_0, p2_1;
    double a2_00;
    double a22_00, a22_01, a22_10, a22_11;
    double a23_00, a23_01, a23_10, a23_11;
    double a24_00, a24_01, a24_10, a24_11;
} BocanEBUR128Coeffs;

/// Precompute the state-space lookahead matrices for a pair of DF2T biquads.
void BocanEBUR128InitCoeffs(
    BocanEBUR128Coeffs *out,
    double b0_1, double b1_1, double b2_1, double a1_1, double a2_1,
    double b0_2, double b1_2, double b2_2, double a1_2, double a2_2
);

/// Process `count` stereo samples through the two cascaded K-weighting biquads
/// in Double precision (2-lane NEON `float64x2_t`, L and R in parallel) using
/// 2-sample state-space lookahead to halve the serial FMA recurrence depth.
/// Simultaneously accumulates squared output energy and exact input peak
/// magnitude (for linear-interpolated true-peak, which equals max |x| by
/// convexity of |.|).
void BocanEBUR128ProcessChunk(
    const float *left, const float *right, uint32_t count,
    const BocanEBUR128Coeffs *coeffs,
    double *s1L, double *s2L, double *s1R, double *s2R,
    double *t1L, double *t2L, double *t1R, double *t2R,
    double *sumSqL, double *sumSqR,
    float *peakL, float *peakR
);

/// Mix `count` stereo frames where both outgoing and incoming are present,
/// strictly inside `[0, length)`. Uses a 4-lane NEON Double complex-phasor
/// recurrence re-anchored from exact `cos`/`sin` every 256 frames (zero heap
/// allocations, max error ~1e-7 vs scalar Double trig).
void BocanCrossfadeMixStereoF64(
    const float *outL, const float *outR,
    const float *inL, const float *inR,
    float *dstL, float *dstR,
    int64_t startFrame, int64_t length, uint32_t count
);

/// Incoming-only fade tail for stereo frames strictly inside `[0, length)`
/// when the outgoing track has ended.
void BocanCrossfadeFadeInStereoF64(
    const float *inL, const float *inR,
    float *dstL, float *dstR,
    int64_t startFrame, int64_t length, uint32_t count
);

/// Single-pass NEON audio tap analysis for stereo non-interleaved Float32 PCM:
/// computes `monoOut[i] = 0.5f * (left[i] + right[i])`, RMS, and peak absolute
/// amplitude in one L1-resident pass (replacing 4 separate vDSP sweeps).
void BocanTapAnalyzeStereoF32(
    const float *left, const float *right,
    float *monoOut, uint32_t count,
    float *rmsOut, float *peakOut
);

/// Single-pass NEON audio tap analysis for mono Float32 PCM: computes RMS and
/// peak absolute amplitude in one pass.
void BocanTapAnalyzeMonoF32(
    const float *src, uint32_t count,
    float *rmsOut, float *peakOut
);

// MARK: - Overload watch (#739)
//
// Core Audio reports an IO cycle that missed its deadline through the
// device's `kAudioDeviceProcessorOverload` property, and calls the listener
// synchronously on the real-time IO thread. The listener here is a C
// function that only increments an atomic counter: no Swift, no allocation,
// no lock. Swift reads the counter from a normal thread and logs the change.

/// Overloaded IO cycles counted since the process started, across every
/// device that was watched. Safe to read from any thread.
uint64_t BocanOverloadCount(void);

/// Start counting the overloads of `device`. Returns the Core Audio status.
OSStatus BocanOverloadWatchStart(AudioObjectID device);

/// Stop counting the overloads of `device`. Returns the Core Audio status.
OSStatus BocanOverloadWatchStop(AudioObjectID device);

NS_ASSUME_NONNULL_END
