import CFFmpeg
import Foundation

// MARK: - FFmpegDecoder.FFContext

extension FFmpegDecoder {
    /// RAII owner of every FFmpeg C allocation the decoder makes.
    ///
    /// Cleanup contract (#295): each resource is parked on a property the
    /// instant it's allocated, and every free in `deinit` is NULL-safe, so a
    /// throw partway through construction still tears down cleanly. That's
    /// why `openAndConfigure` assigns `ctx.codecCtx` *before* the throwing
    /// `avcodec_open2` call. The one allocation not owned here until fully
    /// built is the SWR resampler -- `buildSWR` frees it on its own throw
    /// paths and only hands back a live pointer to park on `swrCtx`.
    /// Internal, not private, so the seek in `FFmpegDecoder+Seek.swift` can
    /// reach it.
    final class FFContext {
        var formatCtx: UnsafeMutablePointer<AVFormatContext>?
        var codecCtx: UnsafeMutablePointer<AVCodecContext>?
        var swrCtx: OpaquePointer?
        var streamIndex: Int32 = -1
        var packet: UnsafeMutablePointer<AVPacket>?
        var frame: UnsafeMutablePointer<AVFrame>?
        /// Reusable planar float scratch buffers for `swr_convert`, eliminating
        /// per-frame `channels` heap allocations (~1.5–2 MB/s churn during playback).
        var swrPlanes: [UnsafeMutableRawPointer] = []
        var swrPlaneCapacityFrames = 0

        init() {
            self.packet = av_packet_alloc()
            self.frame = av_frame_alloc()
        }

        func ensureSwrPlanes(channels: Int, frames: Int) -> [UnsafeMutableRawPointer] {
            if self.swrPlanes.count != channels || frames > self.swrPlaneCapacityFrames {
                for plane in self.swrPlanes {
                    plane.deallocate()
                }
                let cap = max(frames, 4096)
                let byteCount = cap * MemoryLayout<Float>.size
                self.swrPlanes = (0 ..< channels).map { _ in
                    UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
                }
                self.swrPlaneCapacityFrames = cap
            }
            return self.swrPlanes
        }

        func releaseSwrPlanes() {
            for plane in self.swrPlanes {
                plane.deallocate()
            }
            self.swrPlanes.removeAll(keepingCapacity: false)
            self.swrPlaneCapacityFrames = 0
        }

        deinit {
            // Order not significant: every free is NULL-safe, so this covers partial-alloc state.
            self.releaseSwrPlanes()
            av_packet_free(&packet)
            av_frame_free(&frame)
            var swr = swrCtx
            swr_free(&swr)
            var codec = codecCtx
            avcodec_free_context(&codec)
            var fmt = formatCtx
            avformat_close_input(&fmt)
        }
    }
}
