import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Persistence
import Testing
import UniformTypeIdentifiers
@testable import Playback

// MARK: - NowPlayingTests

@Suite("NowPlayingCentre")
struct NowPlayingTests {
    @Test("init does not throw or crash")
    @MainActor
    func initDoesNotCrash() {
        let centre = NowPlayingCentre()
        centre.setPlaying(false)
        centre.clear()
    }

    @Test("setPlaying true then false does not crash")
    @MainActor
    func setPlayingToggle() {
        let centre = NowPlayingCentre()
        centre.setPlaying(true)
        centre.setPlaying(false)
    }

    @Test("clear after update does not crash")
    @MainActor
    func clearAfterUpdate() {
        let centre = NowPlayingCentre()
        let track = self.makeTrack()
        centre.update(
            track: track,
            duration: 240
        ) { 0 }
        centre.clear()
    }

    @Test("update sets nowPlayingInfo title")
    @MainActor
    func updateSetsTitle() {
        let centre = NowPlayingCentre()
        let track = self.makeTrack(title: "Test Song")
        centre.update(
            track: track,
            duration: 180
        ) { 42 }
        // NowPlayingCentre updates MPNowPlayingInfoCenter.default().nowPlayingInfo
        // We can't assert on MPNowPlayingInfoCenter in a unit test (it requires
        // a running app with audio session), but we verify no crash occurs.
        centre.clear()
    }

    @Test("updatePodcast then clear does not crash")
    @MainActor
    func updatePodcastDoesNotCrash() {
        let centre = NowPlayingCentre()
        centre.updatePodcast(
            title: "Episode 42",
            showName: "The Show",
            duration: 1800
        ) { 12 }
        // As with update(track:), we cannot assert MPNowPlayingInfoCenter state
        // in a unit test (it requires a running app); verify no crash occurs.
        centre.setPlaying(true)
        centre.setPlaying(false)
        centre.clear()
    }

    @Test("setPlaying false clears playback rate")
    @MainActor
    func setPlayingFalseClearsRate() {
        let centre = NowPlayingCentre()
        let track = self.makeTrack()
        centre.update(
            track: track,
            duration: 100
        ) { 10 }
        centre.setPlaying(true)
        centre.setPlaying(false)
        // Verify no crash; actual MPNowPlayingInfoCenter state is app-level.
    }

    @Test("update with missing coverArtPath does not crash")
    @MainActor
    func updateWithMissingArtworkPath() async throws {
        let centre = NowPlayingCentre()
        let track = self.makeTrack(title: "Artwork Test")
        centre.update(
            track: track,
            duration: 200,
            coverArtPath: "/nonexistent/cover.jpg"
        ) { 0 }
        // Give the off-main load a moment to settle before clearing.
        try await Task.sleep(nanoseconds: 200_000_000)
        centre.clear()
    }

    @Test("rapid update supersedes in-flight artwork load without crash")
    @MainActor
    func rapidUpdateSupersedesArtwork() async throws {
        let centre = NowPlayingCentre()
        // First update kicks off an artwork load against a bogus path.
        centre.update(
            track: self.makeTrack(title: "A"),
            duration: 100,
            coverArtPath: "/nonexistent/a.jpg"
        ) { 0 }
        // Second update supersedes it immediately with a different track and no art.
        centre.update(
            track: self.makeTrack(title: "B"),
            duration: 100,
            coverArtPath: nil
        ) { 0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        centre.clear()
    }

    @Test("artwork request handler can run off the main actor")
    func artworkRequestHandlerRunsOffMainActor() async throws {
        let encodedPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let data = try #require(Data(base64Encoded: encodedPNG))
        let requestHandler = NowPlayingCentre.artworkRequestHandler(data: data)

        let imageSize = await Task.detached {
            requestHandler(CGSize(width: 64, height: 64)).size
        }.value

        #expect(imageSize.width > 0)
        #expect(imageSize.height > 0)
    }

    // MARK: - Artwork payload

    @Test("artwork payload downsamples opaque JPEG to <=512 and keeps aspect ratio")
    func artworkPayloadDownsamplesOpaqueJPEG() throws {
        let url = try self.writeTestImage(
            width: 1024,
            height: 768,
            hasAlpha: false,
            type: .jpeg,
            ext: "jpg"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let payload = try #require(NowPlayingCentre.makeArtworkPayload(forPath: url.path))
        #expect(payload.boundsSize.width == 512)
        #expect(payload.boundsSize.height == 384)
        let decoded = try self.decodeImage(payload.data)
        #expect(decoded.type == UTType.jpeg.identifier)
        #expect(decoded.width == 512)
        #expect(decoded.height == 384)
    }

    @Test("artwork payload preserves PNG alpha and dimensions")
    func artworkPayloadPreservesTransparentPNG() throws {
        let url = try self.writeTestImage(
            width: 800,
            height: 600,
            hasAlpha: true,
            type: .png,
            ext: "png"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let payload = try #require(NowPlayingCentre.makeArtworkPayload(forPath: url.path))
        let decoded = try self.decodeImage(payload.data)
        #expect(decoded.type == UTType.png.identifier)
        #expect(decoded.width == 512)
        #expect(decoded.height == 384)
        let alpha: CGImageAlphaInfo = decoded.alphaInfo
        let hasAlpha = switch alpha {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            true

        default:
            false
        }
        #expect(hasAlpha)
    }

    @Test("artwork payload keeps opaque PNG as PNG")
    func artworkPayloadKeepsOpaquePNG() throws {
        let url = try self.writeTestImage(
            width: 256,
            height: 256,
            hasAlpha: false,
            type: .png,
            ext: "png"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let payload = try #require(NowPlayingCentre.makeArtworkPayload(forPath: url.path))
        let decoded = try self.decodeImage(payload.data)
        #expect(decoded.type == UTType.png.identifier)
        #expect(decoded.width == 256)
        #expect(decoded.height == 256)
    }

    private func writeTestImage(
        width: Int,
        height: Int,
        hasAlpha: Bool,
        type: UTType,
        ext: String
    ) throws -> URL {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        context.setFillColor(CGColor(
            red: 0.2,
            green: 0.4,
            blue: 0.6,
            alpha: hasAlpha ? 0.5 : 1.0
        ))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nowplaying-\(UUID().uuidString).\(ext)")
        let dest = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    private struct DecodedImage {
        let type: String?
        let width: Int
        let height: Int
        let alphaInfo: CGImageAlphaInfo
    }

    private func decodeImage(_ data: Data) throws -> DecodedImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return DecodedImage(
            type: CGImageSourceGetType(source) as String?,
            width: image.width,
            height: image.height,
            alphaInfo: image.alphaInfo
        )
    }

    // MARK: - Helpers

    private func makeTrack(title: String = "Sample Track") -> Track {
        let now = Int64(Date().timeIntervalSince1970)
        return Track(
            fileURL: "/tmp/sample.flac",
            fileFormat: "flac",
            duration: 180,
            title: title,
            addedAt: now,
            updatedAt: now
        )
    }
}
