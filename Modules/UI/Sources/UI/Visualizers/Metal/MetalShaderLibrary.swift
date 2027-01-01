import Foundation
import Metal
import Observability

// MARK: - MetalShaderError

/// Errors raised while loading or compiling a Metal shader source.
enum MetalShaderError: Error {
    /// No `Resources/Shaders/<name>.metal` resource was found in the module bundle.
    case resourceNotFound(name: String)
    /// `device.makeLibrary(source:options:)` failed; carries the compiler diagnostics.
    case compilationFailed(name: String, diagnostics: String)
}

// MARK: - MetalArchiveStorage

/// On-disk location and bounds for the per-device Metal binary archive cache.
struct MetalArchiveStorage: Hashable, Sendable {
    /// Default 2 MB cap so stale archive entries cannot grow without bound.
    static let defaultMaxBytes = 2 * 1024 * 1024

    /// Directory that contains this device's archive files.
    let directory: URL
    /// Optional build tag that replaces the macOS version tag in the filename.
    let versionTag: String?
    /// Maximum serialized archive size in bytes.
    let maxBytes: Int

    /// Creates storage that uses the default archive size cap.
    init(directory: URL, versionTag: String? = nil) {
        self.directory = directory
        self.versionTag = versionTag
        self.maxBytes = Self.defaultMaxBytes
    }

    /// Creates storage with an explicit archive size cap.
    init(directory: URL, versionTag: String?, maxBytes: Int) {
        self.directory = directory
        self.versionTag = versionTag
        self.maxBytes = maxBytes
    }
}

// MARK: - MetalShaderLibrary

/// Loads and compiles Metal shaders at runtime from bundled `.metal` source,
/// caching the resulting `MTLLibrary` per device-and-name.
///
/// **Why runtime compilation rather than a prebuilt `default.metallib`?**
/// SwiftPM can in principle compile `.metal` sources into a metallib, but the
/// behaviour differs between `xcodebuild`, `swift build`, and `swift test`, and
/// this module's tests run under `swift test` (`make test-ui`). One code path
/// that works identically everywhere beats a faster path that works in three of
/// four contexts. Shaders are small; compilation costs a few milliseconds, once
/// per renderer lifetime, and the result is cached.
@MainActor
enum MetalShaderLibrary {
    private nonisolated static let log = AppLogger.make(.ui)

    /// Compiled libraries keyed by `"<deviceRegistryID>:<name>"`, so two devices
    /// (e.g. a future eGPU) never share a library and repeated lookups are free.
    private static var cache: [String: MTLLibrary] = [:]

    /// Loads `Resources/Shaders/<name>.metal` from `Bundle.module`, compiles it,
    /// and caches the library. Subsequent calls with the same name and device
    /// return the cached instance.
    ///
    /// - Throws: ``MetalShaderError/resourceNotFound(name:)`` if the resource is
    ///   missing, ``MetalShaderError/compilationFailed(name:diagnostics:)`` on a
    ///   compiler error.
    static func library(named name: String, device: MTLDevice) throws -> MTLLibrary {
        if let cached = self.cache[cacheKey(name: name, device: device)] {
            return cached
        }
        guard let url = Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders") else {
            self.log.error("visualizer.metal.shader.missing", ["name": name])
            throw MetalShaderError.resourceNotFound(name: name)
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        return try self.compile(name: name, source: source, device: device)
    }

    /// Returns the compiler options shared by every visualizer shader.
    static func makeCompileOptions() -> MTLCompileOptions {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        return options
    }

    /// Compiles `source` into a library, caching it under `name`. Exposed for
    /// tests so runtime compilation can be proven without a bundled `.metal`
    /// file, and shared by ``library(named:device:)``.
    static func compile(name: String, source: String, device: MTLDevice) throws -> MTLLibrary {
        let key = Self.cacheKey(name: name, device: device)
        if let cached = self.cache[key] {
            return cached
        }
        let start = DispatchTime.now()
        let options = Self.makeCompileOptions()
        do {
            let library = try device.makeLibrary(source: source, options: options)
            self.cache[key] = library
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            self.log.debug("visualizer.metal.shader.compiled", ["name": name, "ms": ms])
            return library
        } catch {
            self.log.error("visualizer.metal.shader.failed", [
                "name": name,
                "error": String(reflecting: error),
            ])
            throw MetalShaderError.compilationFailed(name: name, diagnostics: String(describing: error))
        }
    }

    /// Builds a render pipeline state backed by the per-device on-disk
    /// `MTLBinaryArchive`. On a cache miss the pipeline is compiled and persisted;
    /// warm hits skip both archive mutation and disk writes. A loaded archive
    /// that makes pipeline creation fail is discarded and the pipeline is retried
    /// once without it.
    static func makePipelineState(
        device: MTLDevice,
        descriptor: MTLRenderPipelineDescriptor
    ) throws -> MTLRenderPipelineState {
        try MetalBinaryArchiveCache.shared.makePipelineState(
            device: device,
            descriptor: descriptor,
            storage: self.defaultArchiveStorage()
        ) { device, descriptor in
            try device.makeRenderPipelineState(descriptor: descriptor)
        }
    }

    /// Builds a render pipeline state with injectable archive storage and
    /// pipeline creation so tests can exercise recovery paths.
    static func makePipelineState(
        device: MTLDevice,
        descriptor: MTLRenderPipelineDescriptor,
        storage: MetalArchiveStorage?,
        createPipeline: (MTLDevice, MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState
    ) throws -> MTLRenderPipelineState {
        try MetalBinaryArchiveCache.shared.makePipelineState(
            device: device,
            descriptor: descriptor,
            storage: storage
        ) { device, descriptor in
            try createPipeline(device, descriptor)
        }
    }

    /// Returns the versioned on-disk URL for an archive and device.
    static func archiveFileURL(for device: MTLDevice, storage: MetalArchiveStorage) -> URL {
        MetalBinaryArchiveCache.shared.archiveFileURL(for: device, storage: storage)
    }

    private static func defaultArchiveStorage() -> MetalArchiveStorage? {
        guard let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return MetalArchiveStorage(
            directory: cacheDirectory.appendingPathComponent("io.cloudcauldron.bocan/MetalBinaryArchives", isDirectory: true)
        )
    }

    private static func cacheKey(name: String, device: MTLDevice) -> String {
        "\(device.registryID):\(name)"
    }

    #if DEBUG
        /// Waits until all background archive writes finish.
        static func waitForArchiveWritesForTesting() async {
            await MetalBinaryArchiveCache.shared.waitForWritesForTesting()
        }

        /// Returns how many times this test storage has saved its archive.
        static func archiveWriteCountForTesting(device: MTLDevice, storage: MetalArchiveStorage) -> Int {
            MetalBinaryArchiveCache.shared.writeCountForTesting(device: device, storage: storage)
        }

        /// Removes in-memory cache entries for a temporary test directory.
        static func removeArchiveCacheForTesting(directory: URL) {
            MetalBinaryArchiveCache.shared.removeCacheForTesting(directory: directory)
        }
    #endif
}
