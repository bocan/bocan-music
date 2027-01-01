import AppKit
import Foundation
import Testing
@testable import UI

// MARK: - CoverMosaicGeneratorTests

/// Unit tests for the shared cover-mosaic engine (ADR-072). Each test uses a
/// fresh generator instance so the singleton's cache never leaks across tests.
@Suite("CoverMosaicGenerator")
@MainActor
struct CoverMosaicGeneratorTests {
    @Test("Composes 1 to 4 images into a square", arguments: 1 ... 4)
    func composesSquare(count: Int) async throws {
        let paths = try (0 ..< count).map { _ in try TestImage.solidPNG().path }
        let generator = CoverMosaicGenerator()
        let image = await generator.mosaic(paths: paths, version: 0)
        let unwrapped = try #require(image)
        #expect(unwrapped.size.width == unwrapped.size.height)
        #expect(unwrapped.size.width > 0)
    }

    @Test("Empty path list yields nil")
    func emptyYieldsNil() async {
        let generator = CoverMosaicGenerator()
        let image = await generator.mosaic(paths: [], version: 0)
        #expect(image == nil)
    }

    @Test("Cache returns the identical instance on a second call")
    func cacheIdentity() async throws {
        let path = try TestImage.solidPNG().path
        let generator = CoverMosaicGenerator()
        let first = try #require(await generator.mosaic(paths: [path], version: 0))
        let second = try #require(await generator.mosaic(paths: [path], version: 0))
        #expect(first === second)
    }

    @Test("A different version key composes a fresh image")
    func versionInvalidates() async throws {
        let path = try TestImage.solidPNG().path
        let generator = CoverMosaicGenerator()
        let v0 = try #require(await generator.mosaic(paths: [path], version: 0))
        let v1 = try #require(await generator.mosaic(paths: [path], version: 1))
        #expect(v0 !== v1)
    }

    @Test("A different side length key composes a fresh image")
    func sideLengthInvalidates() async throws {
        let path = try TestImage.solidPNG().path
        let generator = CoverMosaicGenerator()
        let small = try #require(await generator.mosaic(paths: [path], version: 0, sideLength: 144))
        let large = try #require(await generator.mosaic(paths: [path], version: 0, sideLength: 288))
        #expect(small !== large)
        #expect(large.size.width > small.size.width)
    }
}
