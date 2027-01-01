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
    private static let log = AppLogger.make(.ui)

    /// Compiled libraries keyed by `"<deviceRegistryID>:<name>"`, so two devices
    /// (e.g. a future eGPU) never share a library and repeated lookups are free.
    private static var cache: [String: MTLLibrary] = [:]

    /// Per-device `MTLBinaryArchive` cache storing compiled Apple Silicon GPU
    /// pipeline binaries on disk so warm launches skip pipeline compilation.
    private static var binaryArchives: [UInt64: ArchiveEntry] = [:]

    /// The on-disk cache is an optional accelerator. Errors never prevent a
    /// pipeline from being created in memory.
    private final class ArchiveEntry {
        let archive: MTLBinaryArchive
        let url: URL
        let manifestURL: URL
        var persistedKeys: Set<String>

        init(archive: MTLBinaryArchive, url: URL, manifestURL: URL, persistedKeys: Set<String>) {
            self.archive = archive
            self.url = url
            self.manifestURL = manifestURL
            self.persistedKeys = persistedKeys
        }
    }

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

    /// Compiles `source` into a library, caching it under `name`. Exposed for
    /// tests so runtime compilation can be proven without a bundled `.metal`
    /// file, and shared by ``library(named:device:)``.
    static func compile(name: String, source: String, device: MTLDevice) throws -> MTLLibrary {
        let key = Self.cacheKey(name: name, device: device)
        if let cached = self.cache[key] {
            return cached
        }
        let start = DispatchTime.now()
        let options = MTLCompileOptions()
        options.mathMode = .fast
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
    /// warm hits skip both the archive mutation and the disk write. If a loaded
    /// archive makes pipeline creation fail, the archive is discarded and the
    /// pipeline is retried without it.
    static func makePipelineState(
        device: MTLDevice,
        descriptor: MTLRenderPipelineDescriptor
    ) throws -> MTLRenderPipelineState {
        var archiveRecord = self.binaryArchive(for: device)
        if let archive = archiveRecord?.archive {
            descriptor.binaryArchives = [archive]
        }
        let pipelineKey = Self.pipelineCacheKey(for: descriptor)
        let pipeline: MTLRenderPipelineState
        do {
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            guard let failedRecord = archiveRecord else { throw error }
            self.log.warning("visualizer.metal.archive.pipelineFailed", [
                "error": String(reflecting: error),
            ])
            self.discardBinaryArchive(for: device, entry: failedRecord)
            archiveRecord = nil
            descriptor.binaryArchives = []
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        }

        if let archiveRecord, !archiveRecord.persistedKeys.contains(pipelineKey) {
            do {
                try archiveRecord.archive.addRenderPipelineFunctions(descriptor: descriptor)
                var keys = archiveRecord.persistedKeys
                keys.insert(pipelineKey)
                try Self.persistArchive(archiveRecord, keys: keys)
                archiveRecord.persistedKeys = keys
            } catch {
                self.log.warning("visualizer.metal.archive.saveFailed", [
                    "error": String(reflecting: error),
                ])
            }
        }
        return pipeline
    }

    private static func discardBinaryArchive(for device: MTLDevice, entry: ArchiveEntry) {
        if self.binaryArchives[device.registryID] === entry {
            self.binaryArchives[device.registryID] = nil
        }
        self.removeFileIfPresent(entry.url)
        self.removeFileIfPresent(entry.manifestURL)
    }

    // MARK: - Binary archive cache

    private static func binaryArchive(for device: MTLDevice) -> ArchiveEntry? {
        if let cached = self.binaryArchives[device.registryID] {
            return cached
        }
        guard let directory = Self.archiveDirectory() else {
            return nil
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osTag = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let url = directory.appendingPathComponent("bocan-v1-\(osTag)-\(device.registryID).metallib")
        let manifestURL = url.appendingPathExtension("keys")
        let fileManager = FileManager.default
        let archiveExists = fileManager.fileExists(atPath: url.path)
        var persistedKeys: Set<String> = []
        if archiveExists, fileManager.fileExists(atPath: manifestURL.path) {
            persistedKeys = Self.readPersistedKeys(at: manifestURL)
        } else if !archiveExists {
            Self.removeFileIfPresent(manifestURL)
        }

        let archiveDescriptor = MTLBinaryArchiveDescriptor()
        if archiveExists {
            archiveDescriptor.url = url
        }
        do {
            let archive = try device.makeBinaryArchive(descriptor: archiveDescriptor)
            return self.storeArchive(
                archive: archive,
                url: url,
                manifestURL: manifestURL,
                persistedKeys: archiveExists ? persistedKeys : []
            )
        } catch {
            self.log.debug("visualizer.metal.archive.loadFailed", ["error": String(reflecting: error)])
            Self.removeFileIfPresent(url)
            Self.removeFileIfPresent(manifestURL)
            return self.makeFreshArchive(device: device, url: url, manifestURL: manifestURL)
        }
    }

    private static func archiveDirectory() -> URL? {
        guard let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = cacheDir.appendingPathComponent("io.cloudcauldron.bocan/MetalBinaryArchives", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            self.log.debug("visualizer.metal.archive.dirFailed", ["error": String(reflecting: error)])
            return nil
        }
        return directory
    }

    private static func readPersistedKeys(at manifestURL: URL) -> Set<String> {
        do {
            let text = try String(contentsOf: manifestURL, encoding: .utf8)
            return Set(text.split(separator: "\n").map(String.init))
        } catch {
            self.log.debug("visualizer.metal.archive.manifestReadFailed", [
                "error": String(reflecting: error),
            ])
            return []
        }
    }

    private static func makeFreshArchive(device: MTLDevice, url: URL, manifestURL: URL) -> ArchiveEntry? {
        do {
            let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
            return self.storeArchive(archive: archive, url: url, manifestURL: manifestURL, persistedKeys: [])
        } catch {
            self.log.debug("visualizer.metal.archive.unavailable", ["error": String(reflecting: error)])
            return nil
        }
    }

    private static func storeArchive(
        archive: MTLBinaryArchive,
        url: URL,
        manifestURL: URL,
        persistedKeys: Set<String>
    ) -> ArchiveEntry {
        let record = ArchiveEntry(
            archive: archive,
            url: url,
            manifestURL: manifestURL,
            persistedKeys: persistedKeys
        )
        self.binaryArchives[archive.device.registryID] = record
        return record
    }

    private static func persistArchive(_ record: ArchiveEntry, keys: Set<String>) throws {
        try record.archive.serialize(to: record.url)
        try keys.sorted().joined(separator: "\n").write(
            to: record.manifestURL,
            atomically: true,
            encoding: .utf8
        )
    }

    private static func removeFileIfPresent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            self.log.debug("visualizer.metal.archive.removeFailed", ["error": String(reflecting: error)])
        }
    }

    private static func pipelineCacheKey(for descriptor: MTLRenderPipelineDescriptor) -> String {
        let attachment = descriptor.colorAttachments[0]
        let fields: [String] = [
            descriptor.vertexFunction?.name ?? "",
            descriptor.fragmentFunction?.name ?? "",
            String(descriptor.colorAttachments[0].pixelFormat.rawValue),
            attachment?.isBlendingEnabled == true ? "1" : "0",
            String(attachment?.rgbBlendOperation.rawValue ?? 0),
            String(attachment?.alphaBlendOperation.rawValue ?? 0),
            String(attachment?.sourceRGBBlendFactor.rawValue ?? 0),
            String(attachment?.sourceAlphaBlendFactor.rawValue ?? 0),
            String(attachment?.destinationRGBBlendFactor.rawValue ?? 0),
            String(attachment?.destinationAlphaBlendFactor.rawValue ?? 0),
            String(descriptor.depthAttachmentPixelFormat.rawValue),
            String(descriptor.stencilAttachmentPixelFormat.rawValue),
        ]
        return fields.joined(separator: "|")
    }

    private static func cacheKey(name: String, device: MTLDevice) -> String {
        "\(device.registryID):\(name)"
    }
}
