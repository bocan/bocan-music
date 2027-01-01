#import "AudioEngineKernels.h"

#import <math.h>
#import <stdatomic.h>
#import <stdlib.h>

#if defined(__aarch64__) || defined(__ARM_NEON)
#import <arm_neon.h>
#define BOCAN_HAS_NEON 1
#else
#define BOCAN_HAS_NEON 0
#endif

/// Applies the parameter events of this cycle. Both units have one parameter,
/// at address 0. Returns the new value, or `current` when there is no event.
static inline float BocanLatestParameter(const AURenderEvent *_Nullable event, float current) {
    float value = current;
    while (event != NULL) {
        if ((event->head.eventType == AURenderEventParameter || event->head.eventType == AURenderEventParameterRamp) &&
            event->parameter.parameterAddress == 0) {
            value = event->parameter.value;
        }
        event = event->head.next;
    }
    return value;
}

/// The two channels of a non-interleaved stereo buffer list. Returns false
/// when the list is not stereo, and the caller then passes the audio through.
static inline bool BocanStereoChannels(AudioBufferList *data, float *_Nullable *_Nonnull left,
                                       float *_Nullable *_Nonnull right) {
    if (data->mNumberBuffers < 2) {
        return false;
    }
    *left = (float *)data->mBuffers[0].mData;
    *right = (float *)data->mBuffers[1].mData;
    return *left != NULL && *right != NULL;
}

// MARK: - Stereo width

@implementation BocanStereoExpanderKernelUnit

- (nullable instancetype)initWithComponentDescription:(AudioComponentDescription)componentDescription
                                              options:(AudioComponentInstantiationOptions)options
                                                error:(NSError **)outError {
    self = [super initWithComponentDescription:componentDescription options:options error:outError];
    if (self != nil) {
        _renderState = calloc(1, sizeof(BocanStereoExpanderState));
        _renderState->width = 1.0f;
    }
    return self;
}

- (void)dealloc {
    free(_renderState);
}

- (AUInternalRenderBlock)internalRenderBlock {
    // Capture only the raw pointer, never `self`.
    BocanStereoExpanderState *state = _renderState;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                              const AURenderEvent *realtimeEventListHead, AURenderPullInputBlock pullInputBlock) {
      state->width = BocanLatestParameter(realtimeEventListHead, state->width);

      if (pullInputBlock == nil) {
          return kAudioUnitErr_NoConnection;
      }
      AudioUnitRenderActionFlags pullFlags = 0;
      AUAudioUnitStatus status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, outputData);
      if (status != noErr) {
          return status;
      }

      const float width = state->width;
      // At unity width the mid/side transform is an identity; skip the math.
      if (fabsf(width - 1.0f) <= 1e-4f) {
          return noErr;
      }
      float *left;
      float *right;
      if (!BocanStereoChannels(outputData, &left, &right)) {
          return noErr;
      }

      // Algebraic simplification:
      //   mid + side = 0.5*(1 + width)*l + 0.5*(1 - width)*r
      //   mid - side = 0.5*(1 + width)*r + 0.5*(1 - width)*l
      const float cSame = 0.5f * (1.0f + width);
      const float cCross = 0.5f * (1.0f - width);
      AUAudioFrameCount i = 0;

#if BOCAN_HAS_NEON
      const float32x4_t vSame = vdupq_n_f32(cSame);
      const float32x4_t vCross = vdupq_n_f32(cCross);
      for (; i + 8 <= frameCount; i += 8) {
          const float32x4_t l0 = vld1q_f32(left + i);
          const float32x4_t r0 = vld1q_f32(right + i);
          const float32x4_t l1 = vld1q_f32(left + i + 4);
          const float32x4_t r1 = vld1q_f32(right + i + 4);
          vst1q_f32(left + i, vfmaq_f32(vmulq_f32(l0, vSame), r0, vCross));
          vst1q_f32(right + i, vfmaq_f32(vmulq_f32(r0, vSame), l0, vCross));
          vst1q_f32(left + i + 4, vfmaq_f32(vmulq_f32(l1, vSame), r1, vCross));
          vst1q_f32(right + i + 4, vfmaq_f32(vmulq_f32(r1, vSame), l1, vCross));
      }
      for (; i + 4 <= frameCount; i += 4) {
          const float32x4_t l = vld1q_f32(left + i);
          const float32x4_t r = vld1q_f32(right + i);
          vst1q_f32(left + i, vfmaq_f32(vmulq_f32(l, vSame), r, vCross));
          vst1q_f32(right + i, vfmaq_f32(vmulq_f32(r, vSame), l, vCross));
      }
#endif
      for (; i < frameCount; i++) {
          const float l = left[i];
          const float r = right[i];
          left[i] = cSame * l + cCross * r;
          right[i] = cSame * r + cCross * l;
      }
      return noErr;
    };
}

@end

// MARK: - Crossfeed

@implementation BocanCrossfeedKernelUnit

- (nullable instancetype)initWithComponentDescription:(AudioComponentDescription)componentDescription
                                              options:(AudioComponentInstantiationOptions)options
                                                error:(NSError **)outError {
    self = [super initWithComponentDescription:componentDescription options:options error:outError];
    if (self != nil) {
        _renderState = calloc(1, sizeof(BocanCrossfeedState));
    }
    return self;
}

- (void)dealloc {
    free(_renderState);
}

- (AUInternalRenderBlock)internalRenderBlock {
    BocanCrossfeedState *state = _renderState;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                              const AURenderEvent *realtimeEventListHead, AURenderPullInputBlock pullInputBlock) {
      state->amount = BocanLatestParameter(realtimeEventListHead, state->amount);

      if (pullInputBlock == nil) {
          return kAudioUnitErr_NoConnection;
      }
      AudioUnitRenderActionFlags pullFlags = 0;
      AUAudioUnitStatus status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, outputData);
      if (status != noErr) {
          return status;
      }

      const float amount = state->amount;
      // Transparent when off.
      if (amount <= 1e-4f) {
          return noErr;
      }
      float *left;
      float *right;
      if (!BocanStereoChannels(outputData, &left, &right)) {
          return noErr;
      }

      const float alpha = state->lpAlpha;
      const float beta = 1.0f - alpha;
      float lowL = state->stateL;
      float lowR = state->stateR;
      // Cross-talk level is about -9.5 dB at amount = 1.
      const float level = amount * 0.333f;
      AUAudioFrameCount i = 0;

#if BOCAN_HAS_NEON
      // 8-sample associative prefix-scan for the first-order IIR recurrence
      // low[n] = alpha * low[n-1] + (1 - alpha) * x[n].
      // Computing local 4-sample convolutions first lets L/R and both halves
      // run completely in parallel without waiting on the carried filter state.
      const float a2 = alpha * alpha;
      const float a3 = a2 * alpha;
      const float a4 = a2 * a2;
      const float a5 = a4 * alpha;
      const float a6 = a4 * a2;
      const float a7 = a4 * a3;
      const float a8 = a4 * a4;
      const float32x4_t vA0 = { alpha, a2, a3, a4 };
      const float32x4_t vA1 = { a5, a6, a7, a8 };
      const float32x4_t vLevel = vdupq_n_f32(level);
      const float32x4_t vB = vdupq_n_f32(beta);
      const float32x4_t vAB = vdupq_n_f32(alpha * beta);
      const float32x4_t vA2B = vdupq_n_f32(a2 * beta);
      const float32x4_t vA3B = vdupq_n_f32(a3 * beta);
      const float32x4_t vZero = vdupq_n_f32(0.0f);

      for (; i + 8 <= frameCount; i += 8) {
          const float32x4_t l0 = vld1q_f32(left + i);
          const float32x4_t l1 = vld1q_f32(left + i + 4);
          const float32x4_t r0 = vld1q_f32(right + i);
          const float32x4_t r1 = vld1q_f32(right + i + 4);

          float32x4_t pL0 = vmulq_f32(vB, l0);
          pL0 = vfmaq_f32(pL0, vAB, vextq_f32(vZero, l0, 3));
          pL0 = vfmaq_f32(pL0, vA2B, vextq_f32(vZero, l0, 2));
          pL0 = vfmaq_f32(pL0, vA3B, vextq_f32(vZero, l0, 1));

          float32x4_t pL1 = vmulq_f32(vB, l1);
          pL1 = vfmaq_f32(pL1, vAB, vextq_f32(vZero, l1, 3));
          pL1 = vfmaq_f32(pL1, vA2B, vextq_f32(vZero, l1, 2));
          pL1 = vfmaq_f32(pL1, vA3B, vextq_f32(vZero, l1, 1));

          float32x4_t pR0 = vmulq_f32(vB, r0);
          pR0 = vfmaq_f32(pR0, vAB, vextq_f32(vZero, r0, 3));
          pR0 = vfmaq_f32(pR0, vA2B, vextq_f32(vZero, r0, 2));
          pR0 = vfmaq_f32(pR0, vA3B, vextq_f32(vZero, r0, 1));

          float32x4_t pR1 = vmulq_f32(vB, r1);
          pR1 = vfmaq_f32(pR1, vAB, vextq_f32(vZero, r1, 3));
          pR1 = vfmaq_f32(pR1, vA2B, vextq_f32(vZero, r1, 2));
          pR1 = vfmaq_f32(pR1, vA3B, vextq_f32(vZero, r1, 1));

          pL1 = vfmaq_laneq_f32(pL1, vA0, pL0, 3);
          pR1 = vfmaq_laneq_f32(pR1, vA0, pR0, 3);

          const float32x4_t yL0 = vfmaq_n_f32(pL0, vA0, lowL);
          const float32x4_t yL1 = vfmaq_n_f32(pL1, vA1, lowL);
          const float32x4_t yR0 = vfmaq_n_f32(pR0, vA0, lowR);
          const float32x4_t yR1 = vfmaq_n_f32(pR1, vA1, lowR);

          vst1q_f32(left + i, vfmaq_f32(l0, vLevel, yR0));
          vst1q_f32(left + i + 4, vfmaq_f32(l1, vLevel, yR1));
          vst1q_f32(right + i, vfmaq_f32(r0, vLevel, yL0));
          vst1q_f32(right + i + 4, vfmaq_f32(r1, vLevel, yL1));

          lowL = vgetq_lane_f32(yL1, 3);
          lowR = vgetq_lane_f32(yR1, 3);
      }
#endif
      for (; i < frameCount; i++) {
          const float l = left[i];
          const float r = right[i];
          // First-order IIR low-pass on each channel.
          lowL = alpha * lowL + beta * l;
          lowR = alpha * lowR + beta * r;
          // Mix the filtered opposite channel in.
          left[i] = l + level * lowR;
          right[i] = r + level * lowL;
      }

      // Flush subnormals to zero at block boundary to prevent denormal stalls on silent audio.
      state->stateL = (fabsf(lowL) < 1e-30f) ? 0.0f : lowL;
      state->stateR = (fabsf(lowR) < 1e-30f) ? 0.0f : lowR;
      return noErr;
    };
}

@end

// MARK: - EBUR128 K-weighting kernel

void BocanEBUR128InitCoeffs(
    BocanEBUR128Coeffs *out,
    double b0_1, double b1_1, double b2_1, double a1_1, double a2_1,
    double b0_2, double b1_2, double b2_2, double a1_2, double a2_2
) {
    out->b0_1 = b0_1; out->b1_1 = b1_1; out->b2_1 = b2_1; out->a1_1 = a1_1; out->a2_1 = a2_1;
    out->b0_2 = b0_2; out->b1_2 = b1_2; out->b2_2 = b2_2; out->a1_2 = a1_2; out->a2_2 = a2_2;

    // 2x2 DF2T state-space representation:
    //   s' = A * s + B * x,   y = s1 + b0 * x
    //   A = [ -a1, 1 ; -a2, 0 ],  B = [ b1 - a1*b0 ; b2 - a2*b0 ]
    // 4-sample lookahead:
    //   s[n+4] = A^4 * s[n] + (A^3*B)*x[n] + (A^2*B)*x[n+1] + (A*B)*x[n+2] + B*x[n+3]
    const double g1_1 = b1_1 - a1_1 * b0_1;
    const double g2_1 = b2_1 - a2_1 * b0_1;
    const double a12_00 = a1_1 * a1_1 - a2_1;
    const double a12_01 = -a1_1;
    const double a12_10 = a2_1 * a1_1;
    const double a12_11 = -a2_1;
    const double a13_00 = -a1_1 * a12_00 + a12_10;
    const double a13_01 = -a1_1 * a12_01 + a12_11;
    const double a13_10 = -a2_1 * a12_00;
    const double a13_11 = -a2_1 * a12_01;
    out->g1_1 = g1_1;
    out->g2_1 = g2_1;
    out->a1_00 = -a1_1;
    out->h1_0 = -a1_1 * g1_1 + g2_1;
    out->h1_1 = -a2_1 * g1_1;
    out->q1_0 = a12_00 * g1_1 + a12_01 * g2_1;
    out->q1_1 = a12_10 * g1_1 + a12_11 * g2_1;
    out->p1_0 = a13_00 * g1_1 + a13_01 * g2_1;
    out->p1_1 = a13_10 * g1_1 + a13_11 * g2_1;
    out->a12_00 = a12_00; out->a12_01 = a12_01; out->a12_10 = a12_10; out->a12_11 = a12_11;
    out->a13_00 = a13_00; out->a13_01 = a13_01; out->a13_10 = a13_10; out->a13_11 = a13_11;
    out->a14_00 = a12_00 * a12_00 + a12_01 * a12_10;
    out->a14_01 = a12_00 * a12_01 + a12_01 * a12_11;
    out->a14_10 = a12_10 * a12_00 + a12_11 * a12_10;
    out->a14_11 = a12_10 * a12_01 + a12_11 * a12_11;

    const double g1_2 = b1_2 - a1_2 * b0_2;
    const double g2_2 = b2_2 - a2_2 * b0_2;
    const double a22_00 = a1_2 * a1_2 - a2_2;
    const double a22_01 = -a1_2;
    const double a22_10 = a2_2 * a1_2;
    const double a22_11 = -a2_2;
    const double a23_00 = -a1_2 * a22_00 + a22_10;
    const double a23_01 = -a1_2 * a22_01 + a22_11;
    const double a23_10 = -a2_2 * a22_00;
    const double a23_11 = -a2_2 * a22_01;
    out->g1_2 = g1_2;
    out->g2_2 = g2_2;
    out->a2_00 = -a1_2;
    out->h2_0 = -a1_2 * g1_2 + g2_2;
    out->h2_1 = -a2_2 * g1_2;
    out->q2_0 = a22_00 * g1_2 + a22_01 * g2_2;
    out->q2_1 = a22_10 * g1_2 + a22_11 * g2_2;
    out->p2_0 = a23_00 * g1_2 + a23_01 * g2_2;
    out->p2_1 = a23_10 * g1_2 + a23_11 * g2_2;
    out->a22_00 = a22_00; out->a22_01 = a22_01; out->a22_10 = a22_10; out->a22_11 = a22_11;
    out->a23_00 = a23_00; out->a23_01 = a23_01; out->a23_10 = a23_10; out->a23_11 = a23_11;
    out->a24_00 = a22_00 * a22_00 + a22_01 * a22_10;
    out->a24_01 = a22_00 * a22_01 + a22_01 * a22_11;
    out->a24_10 = a22_10 * a22_00 + a22_11 * a22_10;
    out->a24_11 = a22_10 * a22_01 + a22_11 * a22_11;
}

void BocanEBUR128ProcessChunk(
    const float *left, const float *right, uint32_t count,
    const BocanEBUR128Coeffs *c,
    double *s1L_p, double *s2L_p, double *s1R_p, double *s2R_p,
    double *t1L_p, double *t2L_p, double *t1R_p, double *t2R_p,
    double *sumSqL_p, double *sumSqR_p,
    float *peakL_p, float *peakR_p
) {
    uint32_t i = 0;

#if BOCAN_HAS_NEON
    const float64x2_t vb0_1 = vdupq_n_f64(c->b0_1);
    const float64x2_t vg1_1 = vdupq_n_f64(c->g1_1);
    const float64x2_t vg2_1 = vdupq_n_f64(c->g2_1);
    const float64x2_t vh1_0 = vdupq_n_f64(c->h1_0);
    const float64x2_t vh1_1 = vdupq_n_f64(c->h1_1);
    const float64x2_t vq1_0 = vdupq_n_f64(c->q1_0);
    const float64x2_t vq1_1 = vdupq_n_f64(c->q1_1);
    const float64x2_t vp1_0 = vdupq_n_f64(c->p1_0);
    const float64x2_t vp1_1 = vdupq_n_f64(c->p1_1);
    const float64x2_t vA1_00 = vdupq_n_f64(c->a1_00);
    const float64x2_t vA12_00 = vdupq_n_f64(c->a12_00);
    const float64x2_t vA12_01 = vdupq_n_f64(c->a12_01);
    const float64x2_t vA13_00 = vdupq_n_f64(c->a13_00);
    const float64x2_t vA13_01 = vdupq_n_f64(c->a13_01);
    const float64x2_t vA14_00 = vdupq_n_f64(c->a14_00);
    const float64x2_t vA14_01 = vdupq_n_f64(c->a14_01);
    const float64x2_t vA14_10 = vdupq_n_f64(c->a14_10);
    const float64x2_t vA14_11 = vdupq_n_f64(c->a14_11);

    const float64x2_t vb0_2 = vdupq_n_f64(c->b0_2);
    const float64x2_t vg1_2 = vdupq_n_f64(c->g1_2);
    const float64x2_t vg2_2 = vdupq_n_f64(c->g2_2);
    const float64x2_t vh2_0 = vdupq_n_f64(c->h2_0);
    const float64x2_t vh2_1 = vdupq_n_f64(c->h2_1);
    const float64x2_t vq2_0 = vdupq_n_f64(c->q2_0);
    const float64x2_t vq2_1 = vdupq_n_f64(c->q2_1);
    const float64x2_t vp2_0 = vdupq_n_f64(c->p2_0);
    const float64x2_t vp2_1 = vdupq_n_f64(c->p2_1);
    const float64x2_t vA2_00 = vdupq_n_f64(c->a2_00);
    const float64x2_t vA22_00 = vdupq_n_f64(c->a22_00);
    const float64x2_t vA22_01 = vdupq_n_f64(c->a22_01);
    const float64x2_t vA23_00 = vdupq_n_f64(c->a23_00);
    const float64x2_t vA23_01 = vdupq_n_f64(c->a23_01);
    const float64x2_t vA24_00 = vdupq_n_f64(c->a24_00);
    const float64x2_t vA24_01 = vdupq_n_f64(c->a24_01);
    const float64x2_t vA24_10 = vdupq_n_f64(c->a24_10);
    const float64x2_t vA24_11 = vdupq_n_f64(c->a24_11);

    float64x2_t s1 = { *s1L_p, *s1R_p };
    float64x2_t s2 = { *s2L_p, *s2R_p };
    float64x2_t t1 = { *t1L_p, *t1R_p };
    float64x2_t t2 = { *t2L_p, *t2R_p };
    float64x2_t vSum0 = { *sumSqL_p, *sumSqR_p };
    float64x2_t vSum1 = vdupq_n_f64(0.0);
    float32x4_t vPeakL = vdupq_n_f32(*peakL_p);
    float32x4_t vPeakR = vdupq_n_f32(*peakR_p);

    for (; i + 4 <= count; i += 4) {
        const float32x4_t l4 = vld1q_f32(left + i);
        const float32x4_t r4 = vld1q_f32(right + i);
        vPeakL = vmaxq_f32(vPeakL, vabsq_f32(l4));
        vPeakR = vmaxq_f32(vPeakR, vabsq_f32(r4));

        const float64x2_t l01 = vcvt_f64_f32(vget_low_f32(l4));
        const float64x2_t l23 = vcvt_f64_f32(vget_high_f32(l4));
        const float64x2_t r01 = vcvt_f64_f32(vget_low_f32(r4));
        const float64x2_t r23 = vcvt_f64_f32(vget_high_f32(r4));

        const float64x2_t x0 = vzip1q_f64(l01, r01);
        const float64x2_t x1 = vzip2q_f64(l01, r01);
        const float64x2_t x2 = vzip1q_f64(l23, r23);
        const float64x2_t x3 = vzip2q_f64(l23, r23);

        // Stage 1: input-only terms run in parallel across Apple Silicon's wide
        // SIMD pipelines before touching the carried filter state (s1, s2).
        const float64x2_t z1_1 = vfmaq_f64(vmulq_f64(vb0_1, x1), vg1_1, x0);
        const float64x2_t z1_2 = vfmaq_f64(vfmaq_f64(vmulq_f64(vb0_1, x2), vg1_1, x1), vh1_0, x0);
        const float64x2_t z1_3 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vb0_1, x3), vg1_1, x2),
            vfmaq_f64(vmulq_f64(vh1_0, x1), vq1_0, x0)
        );
        const float64x2_t u1_0 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vg1_1, x3), vh1_0, x2),
            vfmaq_f64(vmulq_f64(vq1_0, x1), vp1_0, x0)
        );
        const float64x2_t u1_1 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vg2_1, x3), vh1_1, x2),
            vfmaq_f64(vmulq_f64(vq1_1, x1), vp1_1, x0)
        );

        const float64x2_t y1_0 = vfmaq_f64(s1, vb0_1, x0);
        const float64x2_t y1_1 = vaddq_f64(vfmaq_f64(s2, vA1_00, s1), z1_1);
        const float64x2_t y1_2 = vfmaq_f64(vfmaq_f64(z1_2, vA12_00, s1), vA12_01, s2);
        const float64x2_t y1_3 = vfmaq_f64(vfmaq_f64(z1_3, vA13_00, s1), vA13_01, s2);

        const float64x2_t ns1 = vfmaq_f64(vfmaq_f64(u1_0, vA14_00, s1), vA14_01, s2);
        s2 = vfmaq_f64(vfmaq_f64(u1_1, vA14_10, s1), vA14_11, s2);
        s1 = ns1;

        // Stage 2: identical 4-sample lookahead on (t1, t2).
        const float64x2_t z2_1 = vfmaq_f64(vmulq_f64(vb0_2, y1_1), vg1_2, y1_0);
        const float64x2_t z2_2 = vfmaq_f64(vfmaq_f64(vmulq_f64(vb0_2, y1_2), vg1_2, y1_1), vh2_0, y1_0);
        const float64x2_t z2_3 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vb0_2, y1_3), vg1_2, y1_2),
            vfmaq_f64(vmulq_f64(vh2_0, y1_1), vq2_0, y1_0)
        );
        const float64x2_t u2_0 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vg1_2, y1_3), vh2_0, y1_2),
            vfmaq_f64(vmulq_f64(vq2_0, y1_1), vp2_0, y1_0)
        );
        const float64x2_t u2_1 = vaddq_f64(
            vfmaq_f64(vmulq_f64(vg2_2, y1_3), vh2_1, y1_2),
            vfmaq_f64(vmulq_f64(vq2_1, y1_1), vp2_1, y1_0)
        );

        const float64x2_t y2_0 = vfmaq_f64(t1, vb0_2, y1_0);
        const float64x2_t y2_1 = vaddq_f64(vfmaq_f64(t2, vA2_00, t1), z2_1);
        const float64x2_t y2_2 = vfmaq_f64(vfmaq_f64(z2_2, vA22_00, t1), vA22_01, t2);
        const float64x2_t y2_3 = vfmaq_f64(vfmaq_f64(z2_3, vA23_00, t1), vA23_01, t2);

        const float64x2_t nt1 = vfmaq_f64(vfmaq_f64(u2_0, vA24_00, t1), vA24_01, t2);
        t2 = vfmaq_f64(vfmaq_f64(u2_1, vA24_10, t1), vA24_11, t2);
        t1 = nt1;

        vSum0 = vfmaq_f64(vSum0, y2_0, y2_0);
        vSum1 = vfmaq_f64(vSum1, y2_1, y2_1);
        vSum0 = vfmaq_f64(vSum0, y2_2, y2_2);
        vSum1 = vfmaq_f64(vSum1, y2_3, y2_3);
    }

    float64x2_t vSum = vaddq_f64(vSum0, vSum1);
    double s1L = vgetq_lane_f64(s1, 0), s1R = vgetq_lane_f64(s1, 1);
    double s2L = vgetq_lane_f64(s2, 0), s2R = vgetq_lane_f64(s2, 1);
    double t1L = vgetq_lane_f64(t1, 0), t1R = vgetq_lane_f64(t1, 1);
    double t2L = vgetq_lane_f64(t2, 0), t2R = vgetq_lane_f64(t2, 1);
    double sumL = vgetq_lane_f64(vSum, 0), sumR = vgetq_lane_f64(vSum, 1);
    float pL = vmaxvq_f32(vPeakL), pR = vmaxvq_f32(vPeakR);
#else
    double s1L = *s1L_p, s1R = *s1R_p;
    double s2L = *s2L_p, s2R = *s2R_p;
    double t1L = *t1L_p, t1R = *t1R_p;
    double t2L = *t2L_p, t2R = *t2R_p;
    double sumL = *sumSqL_p, sumR = *sumSqR_p;
    float pL = *peakL_p, pR = *peakR_p;
#endif

    const double b0_1 = c->b0_1, b1_1 = c->b1_1, b2_1 = c->b2_1, a1_1 = c->a1_1, a2_1 = c->a2_1;
    const double b0_2 = c->b0_2, b1_2 = c->b1_2, b2_2 = c->b2_2, a1_2 = c->a1_2, a2_2 = c->a2_2;
    for (; i < count; i++) {
        const float lf = left[i], rf = right[i];
        const float al = fabsf(lf), ar = fabsf(rf);
        if (al > pL) {
            pL = al;
        }
        if (ar > pR) {
            pR = ar;
        }
        const double l = (double)lf, r = (double)rf;
        const double y1L = b0_1 * l + s1L;
        s1L = b1_1 * l - a1_1 * y1L + s2L;
        s2L = b2_1 * l - a2_1 * y1L;
        const double y2L = b0_2 * y1L + t1L;
        t1L = b1_2 * y1L - a1_2 * y2L + t2L;
        t2L = b2_2 * y1L - a2_2 * y2L;
        sumL += y2L * y2L;

        const double y1R = b0_1 * r + s1R;
        s1R = b1_1 * r - a1_1 * y1R + s2R;
        s2R = b2_1 * r - a2_1 * y1R;
        const double y2R = b0_2 * y1R + t1R;
        t1R = b1_2 * y1R - a1_2 * y2R + t2R;
        t2R = b2_2 * y1R - a2_2 * y2R;
        sumR += y2R * y2R;
    }

    *s1L_p = s1L; *s2L_p = s2L; *s1R_p = s1R; *s2R_p = s2R;
    *t1L_p = t1L; *t2L_p = t2L; *t1R_p = t1R; *t2R_p = t2R;
    *sumSqL_p = sumL; *sumSqR_p = sumR;
    *peakL_p = pL; *peakR_p = pR;
}

// MARK: - CrossfadeMix stereo phasor kernels

void BocanCrossfadeMixStereoF64(
    const float *outL, const float *outR,
    const float *inL, const float *inR,
    float *dstL, float *dstR,
    int64_t startFrame, int64_t length, uint32_t count
) {
    const double dt = (M_PI * 0.5) / (double)length;
    const uint32_t chunk = 256;
    uint32_t idx = 0;

#if BOCAN_HAS_NEON
    // 8-wide NEON Double complex-phasor recurrence (4 independent float64x2_t
    // chains stepping by 8*dt) to saturate Apple Silicon's wide SIMD pipelines.
    const double step8Cos = cos(8.0 * dt);
    const double step8Sin = sin(8.0 * dt);
    const float64x2_t vDC8 = vdupq_n_f64(step8Cos);
    const float64x2_t vDS8 = vdupq_n_f64(step8Sin);
    while (idx < count) {
        uint32_t end = idx + chunk;
        if (end > count) {
            end = count;
        }
        const double a0 = (double)(startFrame + (int64_t)idx) * dt;
        float64x2_t c01 = { cos(a0), cos(a0 + dt) };
        float64x2_t s01 = { sin(a0), sin(a0 + dt) };
        float64x2_t c23 = { cos(a0 + 2.0 * dt), cos(a0 + 3.0 * dt) };
        float64x2_t s23 = { sin(a0 + 2.0 * dt), sin(a0 + 3.0 * dt) };
        float64x2_t c45 = { cos(a0 + 4.0 * dt), cos(a0 + 5.0 * dt) };
        float64x2_t s45 = { sin(a0 + 4.0 * dt), sin(a0 + 5.0 * dt) };
        float64x2_t c67 = { cos(a0 + 6.0 * dt), cos(a0 + 7.0 * dt) };
        float64x2_t s67 = { sin(a0 + 6.0 * dt), sin(a0 + 7.0 * dt) };
        uint32_t i = idx;
        for (; i + 8 <= end; i += 8) {
            const float32x4_t go0 = vcombine_f32(vcvt_f32_f64(c01), vcvt_f32_f64(c23));
            const float32x4_t gi0 = vcombine_f32(vcvt_f32_f64(s01), vcvt_f32_f64(s23));
            const float32x4_t go1 = vcombine_f32(vcvt_f32_f64(c45), vcvt_f32_f64(c67));
            const float32x4_t gi1 = vcombine_f32(vcvt_f32_f64(s45), vcvt_f32_f64(s67));

            vst1q_f32(dstL + i, vfmaq_f32(vmulq_f32(vld1q_f32(outL + i), go0), vld1q_f32(inL + i), gi0));
            vst1q_f32(dstR + i, vfmaq_f32(vmulq_f32(vld1q_f32(outR + i), go0), vld1q_f32(inR + i), gi0));
            vst1q_f32(dstL + i + 4, vfmaq_f32(vmulq_f32(vld1q_f32(outL + i + 4), go1), vld1q_f32(inL + i + 4), gi1));
            vst1q_f32(dstR + i + 4, vfmaq_f32(vmulq_f32(vld1q_f32(outR + i + 4), go1), vld1q_f32(inR + i + 4), gi1));

            const float64x2_t nc01 = vfmsq_f64(vmulq_f64(c01, vDC8), s01, vDS8);
            s01 = vfmaq_f64(vmulq_f64(s01, vDC8), c01, vDS8);
            c01 = nc01;
            const float64x2_t nc23 = vfmsq_f64(vmulq_f64(c23, vDC8), s23, vDS8);
            s23 = vfmaq_f64(vmulq_f64(s23, vDC8), c23, vDS8);
            c23 = nc23;
            const float64x2_t nc45 = vfmsq_f64(vmulq_f64(c45, vDC8), s45, vDS8);
            s45 = vfmaq_f64(vmulq_f64(s45, vDC8), c45, vDS8);
            c45 = nc45;
            const float64x2_t nc67 = vfmsq_f64(vmulq_f64(c67, vDC8), s67, vDS8);
            s67 = vfmaq_f64(vmulq_f64(s67, vDC8), c67, vDS8);
            c67 = nc67;
        }
        for (; i < end; i++) {
            const double a = (double)(startFrame + (int64_t)i) * dt;
            const float go = (float)cos(a);
            const float gi = (float)sin(a);
            dstL[i] = outL[i] * go + inL[i] * gi;
            dstR[i] = outR[i] * go + inR[i] * gi;
        }
        idx = end;
    }
#else
    for (; idx < count; idx++) {
        const double a = (double)(startFrame + (int64_t)idx) * dt;
        const float go = (float)cos(a);
        const float gi = (float)sin(a);
        dstL[idx] = outL[idx] * go + inL[idx] * gi;
        dstR[idx] = outR[idx] * go + inR[idx] * gi;
    }
#endif
}

void BocanCrossfadeFadeInStereoF64(
    const float *inL, const float *inR,
    float *dstL, float *dstR,
    int64_t startFrame, int64_t length, uint32_t count
) {
    const double dt = (M_PI * 0.5) / (double)length;
    const uint32_t chunk = 256;
    uint32_t idx = 0;

#if BOCAN_HAS_NEON
    const double step8Cos = cos(8.0 * dt);
    const double step8Sin = sin(8.0 * dt);
    const float64x2_t vDC8 = vdupq_n_f64(step8Cos);
    const float64x2_t vDS8 = vdupq_n_f64(step8Sin);
    while (idx < count) {
        uint32_t end = idx + chunk;
        if (end > count) {
            end = count;
        }
        const double a0 = (double)(startFrame + (int64_t)idx) * dt;
        float64x2_t c01 = { cos(a0), cos(a0 + dt) };
        float64x2_t s01 = { sin(a0), sin(a0 + dt) };
        float64x2_t c23 = { cos(a0 + 2.0 * dt), cos(a0 + 3.0 * dt) };
        float64x2_t s23 = { sin(a0 + 2.0 * dt), sin(a0 + 3.0 * dt) };
        float64x2_t c45 = { cos(a0 + 4.0 * dt), cos(a0 + 5.0 * dt) };
        float64x2_t s45 = { sin(a0 + 4.0 * dt), sin(a0 + 5.0 * dt) };
        float64x2_t c67 = { cos(a0 + 6.0 * dt), cos(a0 + 7.0 * dt) };
        float64x2_t s67 = { sin(a0 + 6.0 * dt), sin(a0 + 7.0 * dt) };
        uint32_t i = idx;
        for (; i + 8 <= end; i += 8) {
            const float32x4_t gi0 = vcombine_f32(vcvt_f32_f64(s01), vcvt_f32_f64(s23));
            const float32x4_t gi1 = vcombine_f32(vcvt_f32_f64(s45), vcvt_f32_f64(s67));
            vst1q_f32(dstL + i, vmulq_f32(vld1q_f32(inL + i), gi0));
            vst1q_f32(dstR + i, vmulq_f32(vld1q_f32(inR + i), gi0));
            vst1q_f32(dstL + i + 4, vmulq_f32(vld1q_f32(inL + i + 4), gi1));
            vst1q_f32(dstR + i + 4, vmulq_f32(vld1q_f32(inR + i + 4), gi1));

            const float64x2_t nc01 = vfmsq_f64(vmulq_f64(c01, vDC8), s01, vDS8);
            s01 = vfmaq_f64(vmulq_f64(s01, vDC8), c01, vDS8);
            c01 = nc01;
            const float64x2_t nc23 = vfmsq_f64(vmulq_f64(c23, vDC8), s23, vDS8);
            s23 = vfmaq_f64(vmulq_f64(s23, vDC8), c23, vDS8);
            c23 = nc23;
            const float64x2_t nc45 = vfmsq_f64(vmulq_f64(c45, vDC8), s45, vDS8);
            s45 = vfmaq_f64(vmulq_f64(s45, vDC8), c45, vDS8);
            c45 = nc45;
            const float64x2_t nc67 = vfmsq_f64(vmulq_f64(c67, vDC8), s67, vDS8);
            s67 = vfmaq_f64(vmulq_f64(s67, vDC8), c67, vDS8);
            c67 = nc67;
        }
        for (; i < end; i++) {
            const double a = (double)(startFrame + (int64_t)i) * dt;
            const float gi = (float)sin(a);
            dstL[i] = inL[i] * gi;
            dstR[i] = inR[i] * gi;
        }
        idx = end;
    }
#else
    for (; idx < count; idx++) {
        const double a = (double)(startFrame + (int64_t)idx) * dt;
        const float gi = (float)sin(a);
        dstL[idx] = inL[idx] * gi;
        dstR[idx] = inR[idx] * gi;
    }
#endif
}

// MARK: - Single-pass NEON AudioTap analysis

void BocanTapAnalyzeStereoF32(
    const float *left, const float *right,
    float *monoOut, uint32_t count,
    float *rmsOut, float *peakOut
) {
    if (count == 0) {
        *rmsOut = 0.0f;
        *peakOut = 0.0f;
        return;
    }
    uint32_t i = 0;
    float sumSq = 0.0f;
    float peak = 0.0f;

#if BOCAN_HAS_NEON
    const float32x4_t vHalf = vdupq_n_f32(0.5f);
    float32x4_t vSum0 = vdupq_n_f32(0.0f);
    float32x4_t vSum1 = vdupq_n_f32(0.0f);
    float32x4_t vPeak0 = vdupq_n_f32(0.0f);
    float32x4_t vPeak1 = vdupq_n_f32(0.0f);

    for (; i + 8 <= count; i += 8) {
        const float32x4_t m0 = vmulq_f32(vaddq_f32(vld1q_f32(left + i), vld1q_f32(right + i)), vHalf);
        const float32x4_t m1 = vmulq_f32(vaddq_f32(vld1q_f32(left + i + 4), vld1q_f32(right + i + 4)), vHalf);
        vst1q_f32(monoOut + i, m0);
        vst1q_f32(monoOut + i + 4, m1);
        vSum0 = vfmaq_f32(vSum0, m0, m0);
        vSum1 = vfmaq_f32(vSum1, m1, m1);
        vPeak0 = vmaxq_f32(vPeak0, vabsq_f32(m0));
        vPeak1 = vmaxq_f32(vPeak1, vabsq_f32(m1));
    }
    for (; i + 4 <= count; i += 4) {
        const float32x4_t m = vmulq_f32(vaddq_f32(vld1q_f32(left + i), vld1q_f32(right + i)), vHalf);
        vst1q_f32(monoOut + i, m);
        vSum0 = vfmaq_f32(vSum0, m, m);
        vPeak0 = vmaxq_f32(vPeak0, vabsq_f32(m));
    }
    sumSq = vaddvq_f32(vaddq_f32(vSum0, vSum1));
    peak = vmaxvq_f32(vmaxq_f32(vPeak0, vPeak1));
#endif
    for (; i < count; i++) {
        const float m = 0.5f * (left[i] + right[i]);
        monoOut[i] = m;
        sumSq += m * m;
        const float am = fabsf(m);
        if (am > peak) {
            peak = am;
        }
    }
    *rmsOut = sqrtf(sumSq / (float)count);
    *peakOut = peak;
}

void BocanTapAnalyzeMonoF32(
    const float *src, uint32_t count,
    float *rmsOut, float *peakOut
) {
    if (count == 0) {
        *rmsOut = 0.0f;
        *peakOut = 0.0f;
        return;
    }
    uint32_t i = 0;
    float sumSq = 0.0f;
    float peak = 0.0f;

#if BOCAN_HAS_NEON
    float32x4_t vSum0 = vdupq_n_f32(0.0f);
    float32x4_t vSum1 = vdupq_n_f32(0.0f);
    float32x4_t vPeak0 = vdupq_n_f32(0.0f);
    float32x4_t vPeak1 = vdupq_n_f32(0.0f);

    for (; i + 8 <= count; i += 8) {
        const float32x4_t x0 = vld1q_f32(src + i);
        const float32x4_t x1 = vld1q_f32(src + i + 4);
        vSum0 = vfmaq_f32(vSum0, x0, x0);
        vSum1 = vfmaq_f32(vSum1, x1, x1);
        vPeak0 = vmaxq_f32(vPeak0, vabsq_f32(x0));
        vPeak1 = vmaxq_f32(vPeak1, vabsq_f32(x1));
    }
    for (; i + 4 <= count; i += 4) {
        const float32x4_t x = vld1q_f32(src + i);
        vSum0 = vfmaq_f32(vSum0, x, x);
        vPeak0 = vmaxq_f32(vPeak0, vabsq_f32(x));
    }
    sumSq = vaddvq_f32(vaddq_f32(vSum0, vSum1));
    peak = vmaxvq_f32(vmaxq_f32(vPeak0, vPeak1));
#endif
    for (; i < count; i++) {
        const float x = src[i];
        sumSq += x * x;
        const float ax = fabsf(x);
        if (ax > peak) {
            peak = ax;
        }
    }
    *rmsOut = sqrtf(sumSq / (float)count);
    *peakOut = peak;
}

// MARK: - Overload watch

static _Atomic uint64_t BocanOverloads = 0;

static const AudioObjectPropertyAddress BocanOverloadAddress = {
    kAudioDeviceProcessorOverload,
    kAudioObjectPropertyScopeGlobal,
    kAudioObjectPropertyElementMain,
};

/// Runs on the real-time IO thread: count, nothing else.
static OSStatus BocanOverloadListener(AudioObjectID device, UInt32 count, const AudioObjectPropertyAddress *addresses,
                                      void *_Nullable context) {
    (void)device;
    (void)count;
    (void)addresses;
    (void)context;
    atomic_fetch_add_explicit(&BocanOverloads, 1, memory_order_relaxed);
    return noErr;
}

uint64_t BocanOverloadCount(void) {
    return atomic_load_explicit(&BocanOverloads, memory_order_relaxed);
}

OSStatus BocanOverloadWatchStart(AudioObjectID device) {
    return AudioObjectAddPropertyListener(device, &BocanOverloadAddress, BocanOverloadListener, NULL);
}

OSStatus BocanOverloadWatchStop(AudioObjectID device) {
    return AudioObjectRemovePropertyListener(device, &BocanOverloadAddress, BocanOverloadListener, NULL);
}
