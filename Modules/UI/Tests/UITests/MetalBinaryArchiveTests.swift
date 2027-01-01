import Foundation
import Metal
import Testing
@testable import UI

@Suite("Metal binary archive cache")
@MainActor
struct MetalBinaryArchiveCacheTests {
    private struct InjectedPipelineError: Error {}

    private static func source(suffix: String) -> String {
        """
        #include <metal_stdlib>
        using namespace metal;

        vertex float4 test_vertex\(suffix)(uint vid [[vertex_id]]) {
            return float4(0.0, 0.0, 0.0, 1.0);
        }

        fragment float4 test_fragment\(suffix)() {
            return float4(1.0, 1.0, 1.0, 1.0);
        }
        """
    }

    private func makeDescriptor(
        device: MTLDevice,
        libraryName: String,
        suffix: String = ""
    ) throws -> MTLRenderPipelineDescriptor {
        let library = try MetalShaderLibrary.compile(
            name: libraryName,
            source: Self.source(suffix: suffix),
            device: device
        )
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "test_vertex\(suffix)")
        descriptor.fragmentFunction = library.makeFunction(name: "test_fragment\(suffix)")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return descriptor
    }

    private func withTempDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bocan-metal-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try await body(directory)
        } catch {
            await self.cleanup(directory)
            throw error
        }
        await self.cleanup(directory)
    }

    private func cleanup(_ directory: URL) async {
        await MetalShaderLibrary.waitForArchiveWritesForTesting()
        MetalShaderLibrary.removeArchiveCacheForTesting(directory: directory)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("Warm archive hits do not rewrite the archive")
    func warmHitSkipsWrite() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let storage = MetalArchiveStorage(directory: directory)
            let name = "archive-warm-\(UUID().uuidString)"
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            #expect(MetalShaderLibrary.archiveWriteCountForTesting(device: device, storage: storage) == 1)

            let url = MetalShaderLibrary.archiveFileURL(for: device, storage: storage)
            let manifestURL = url.appendingPathExtension("keys")
            let fileManager = FileManager.default
            #expect(url.lastPathComponent.hasPrefix("bocan-v2-"))
            #expect(url.lastPathComponent.contains("-math-fast-"))
            #expect(url.lastPathComponent.hasSuffix("-\(device.registryID).metallib"))
            #expect(fileManager.fileExists(atPath: url.path))
            #expect(fileManager.fileExists(atPath: manifestURL.path))
            let firstData = try Data(contentsOf: url)
            let firstDate = try fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date

            MetalShaderLibrary.removeArchiveCacheForTesting(directory: directory)
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            #expect(MetalShaderLibrary.archiveWriteCountForTesting(device: device, storage: storage) == 0)
            let secondData = try Data(contentsOf: url)
            let secondDate = try fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            #expect(secondData == firstData)
            #expect(secondDate == firstDate)
        }
    }

    @Test("A corrupt archive file is replaced")
    func corruptArchiveRecovers() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let storage = MetalArchiveStorage(directory: directory)
            let url = MetalShaderLibrary.archiveFileURL(for: device, storage: storage)
            let manifestURL = url.appendingPathExtension("keys")
            let garbage = Data([0x00, 0x01, 0x02, 0x03])
            try garbage.write(to: url)
            try Data("not-a-real-key".utf8).write(to: manifestURL)

            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: "archive-corrupt-\(UUID().uuidString)"),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            let saved = try Data(contentsOf: url)
            let manifestText = try String(contentsOf: manifestURL, encoding: .utf8)
            #expect(saved != garbage)
            #expect(saved.count > garbage.count)
            #expect(manifestText != "not-a-real-key")
            #expect(MetalShaderLibrary.archiveWriteCountForTesting(device: device, storage: storage) == 1)
        }
    }

    @Test("Pipeline failure discards the archive and retries without it")
    func pipelineFailureRetriesWithoutArchive() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let storage = MetalArchiveStorage(directory: directory)
            let name = "archive-retry-\(UUID().uuidString)"
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            let url = MetalShaderLibrary.archiveFileURL(for: device, storage: storage)
            let manifestURL = url.appendingPathExtension("keys")
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(MetalShaderLibrary.archiveWriteCountForTesting(device: device, storage: storage) == 1)

            MetalShaderLibrary.removeArchiveCacheForTesting(directory: directory)

            var calls = 0
            var sawAttachedArchive = false
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: storage
            ) { device, descriptor in
                calls += 1
                if descriptor.binaryArchives?.isEmpty == false {
                    sawAttachedArchive = true
                    throw InjectedPipelineError()
                }
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            #expect(calls == 2)
            #expect(sawAttachedArchive)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(!FileManager.default.fileExists(atPath: manifestURL.path))

            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Stale archives and temp files for this device are removed")
    func staleArchivesCleaned() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let storage = MetalArchiveStorage(directory: directory)
            let fileManager = FileManager.default
            let stale = directory.appendingPathComponent("bocan-v1-9.9.9-\(device.registryID).metallib")
            let staleKeys = stale.appendingPathExtension("keys")
            let staleTemp = directory.appendingPathComponent(".bocan-v2-old-\(device.registryID).metallib.tmp")
            let otherDevice = directory.appendingPathComponent("bocan-v1-9.9.9-999999999999.metallib")
            try Data([1]).write(to: stale)
            try Data([2]).write(to: staleKeys)
            try Data([3]).write(to: staleTemp)
            try Data([4]).write(to: otherDevice)

            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: "archive-cleanup-\(UUID().uuidString)"),
                storage: storage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            let current = MetalShaderLibrary.archiveFileURL(for: device, storage: storage)
            #expect(!fileManager.fileExists(atPath: stale.path))
            #expect(!fileManager.fileExists(atPath: staleKeys.path))
            #expect(!fileManager.fileExists(atPath: staleTemp.path))
            #expect(fileManager.fileExists(atPath: otherDevice.path))
            #expect(fileManager.fileExists(atPath: current.path))
        }
    }

    @Test("Changing the version tag changes the archive filename and removes the old one")
    func versionTagChangeUsesNewArchive() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let name = "archive-version-\(UUID().uuidString)"
            let firstStorage = MetalArchiveStorage(directory: directory, versionTag: "version-a")
            let secondStorage = MetalArchiveStorage(directory: directory, versionTag: "version-b")
            let firstURL = MetalShaderLibrary.archiveFileURL(for: device, storage: firstStorage)
            let secondURL = MetalShaderLibrary.archiveFileURL(for: device, storage: secondStorage)
            #expect(firstURL != secondURL)
            #expect(firstURL.lastPathComponent.contains("version-a"))
            #expect(secondURL.lastPathComponent.contains("version-b"))

            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: firstStorage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            #expect(FileManager.default.fileExists(atPath: firstURL.path))

            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: name),
                storage: secondStorage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            #expect(!FileManager.default.fileExists(atPath: firstURL.path))
            #expect(!FileManager.default.fileExists(atPath: firstURL.appendingPathExtension("keys").path))
            #expect(FileManager.default.fileExists(atPath: secondURL.path))
        }
    }

    @Test("An oversized save leaves the previous archive intact")
    func oversizedSavePreservesPreviousArchive() async throws {
        guard let device = MetalSupport.device else { return }
        try await self.withTempDirectory { directory in
            let fullStorage = MetalArchiveStorage(directory: directory, versionTag: "cap")
            let firstName = "archive-cap-base-\(UUID().uuidString)"
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: firstName),
                storage: fullStorage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            let url = MetalShaderLibrary.archiveFileURL(for: device, storage: fullStorage)
            let manifestURL = url.appendingPathExtension("keys")
            let originalArchive = try Data(contentsOf: url)
            let originalManifest = try Data(contentsOf: manifestURL)
            let cappedStorage = MetalArchiveStorage(
                directory: directory,
                versionTag: "cap",
                maxBytes: originalArchive.count + 1
            )
            let secondName = "archive-cap-extra-\(UUID().uuidString)"
            _ = try MetalShaderLibrary.makePipelineState(
                device: device,
                descriptor: self.makeDescriptor(device: device, libraryName: secondName, suffix: "_extra"),
                storage: cappedStorage
            ) { device, descriptor in
                try device.makeRenderPipelineState(descriptor: descriptor)
            }
            await MetalShaderLibrary.waitForArchiveWritesForTesting()
            let archiveAfter = try Data(contentsOf: url)
            let manifestAfter = try Data(contentsOf: manifestURL)
            #expect(archiveAfter == originalArchive)
            #expect(manifestAfter == originalManifest)
            #expect(MetalShaderLibrary.archiveWriteCountForTesting(device: device, storage: cappedStorage) == 0)
        }
    }
}
