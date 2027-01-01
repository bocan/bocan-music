import Foundation
import Metal
import Observability

/// Carries an archive to the writer while `ArchiveRecord.isWriting` keeps the main
/// actor from touching the archive until serialization finishes.
private struct MetalArchiveTransfer: @unchecked Sendable {
    let archive: MTLBinaryArchive
}

/// Main-actor owner of the on-disk `MTLBinaryArchive` cache.
@MainActor
final class MetalBinaryArchiveCache {
    static let shared = MetalBinaryArchiveCache()

    private static let log = AppLogger.make(.ui)

    private var entries: [String: ArchiveRecord] = [:]

    #if DEBUG
        private var pendingWrites = 0
    #endif

    private init() {}

    /// One device archive and the pipeline keys already added to it.
    @MainActor
    private final class ArchiveRecord {
        let archive: MTLBinaryArchive
        let storage: MetalArchiveStorage
        let url: URL
        let manifestURL: URL
        var persistedKeys: Set<String>
        var inMemoryKeys: Set<String>
        var deferredPipelines: [String: MTLRenderPipelineDescriptor] = [:]
        var isWriting = false
        var isDiscarded = false
        var persistenceDisabled = false

        #if DEBUG
            var writeCount = 0
        #endif

        init(
            archive: MTLBinaryArchive,
            storage: MetalArchiveStorage,
            url: URL,
            manifestURL: URL,
            persistedKeys: Set<String>
        ) {
            self.archive = archive
            self.storage = storage
            self.url = url
            self.manifestURL = manifestURL
            self.persistedKeys = persistedKeys
            self.inMemoryKeys = persistedKeys
        }
    }

    /// Builds a pipeline through the archive, retrying once without the archive
    /// if the cached binaries make pipeline creation fail.
    func makePipelineState(
        device: MTLDevice,
        descriptor: MTLRenderPipelineDescriptor,
        storage: MetalArchiveStorage?,
        createPipeline: (MTLDevice, MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState
    ) throws -> MTLRenderPipelineState {
        var archiveRecord = self.binaryArchive(for: device, storage: storage)
        let attachedRecord = Self.attachArchive(archiveRecord, to: descriptor)
        let pipelineKey = Self.pipelineCacheKey(for: descriptor)
        let pipeline: MTLRenderPipelineState
        do {
            pipeline = try createPipeline(device, descriptor)
        } catch {
            guard let failedRecord = attachedRecord else { throw error }
            Self.log.warning("visualizer.metal.archive.pipelineFailed", [
                "error": String(reflecting: error),
            ])
            self.discardBinaryArchive(for: device, entry: failedRecord)
            archiveRecord = nil
            descriptor.binaryArchives = []
            pipeline = try createPipeline(device, descriptor)
        }
        if let archiveRecord {
            self.recordPipeline(key: pipelineKey, descriptor: descriptor, in: archiveRecord)
        }
        return pipeline
    }

    /// Returns the versioned on-disk URL for an archive and device.
    func archiveFileURL(for device: MTLDevice, storage: MetalArchiveStorage) -> URL {
        MetalArchiveFileStore.archiveFileURL(for: device, storage: storage)
    }

    private static func attachArchive(
        _ archiveRecord: ArchiveRecord?,
        to descriptor: MTLRenderPipelineDescriptor
    ) -> ArchiveRecord? {
        guard let archiveRecord, !archiveRecord.isWriting, !archiveRecord.isDiscarded else {
            descriptor.binaryArchives = []
            return nil
        }
        descriptor.binaryArchives = [archiveRecord.archive]
        return archiveRecord
    }

    private func recordPipeline(
        key: String,
        descriptor: MTLRenderPipelineDescriptor,
        in entry: ArchiveRecord
    ) {
        guard !entry.isDiscarded, !entry.inMemoryKeys.contains(key) else { return }
        if entry.isWriting {
            entry.deferredPipelines[key] = descriptor
            return
        }
        guard !entry.persistenceDisabled else { return }
        do {
            try entry.archive.addRenderPipelineFunctions(descriptor: descriptor)
            entry.inMemoryKeys.insert(key)
            self.scheduleArchiveWrite(for: entry)
        } catch {
            Self.log.warning("visualizer.metal.archive.addFailed", [
                "error": String(reflecting: error),
            ])
        }
    }

    private func discardBinaryArchive(for device: MTLDevice, entry: ArchiveRecord) {
        entry.isDiscarded = true
        entry.deferredPipelines.removeAll()
        let key = Self.cacheKey(device: device, storage: entry.storage)
        if self.entries[key] === entry {
            self.entries[key] = nil
        }
        MetalArchiveFileStore.removeFileIfPresent(entry.url)
        MetalArchiveFileStore.removeFileIfPresent(entry.manifestURL)
    }

    // MARK: - Loading

    private static func cacheKey(device: MTLDevice, storage: MetalArchiveStorage) -> String {
        let directory = storage.directory.standardizedFileURL.path
        return "\(device.registryID)|\(directory)|\(storage.versionTag ?? "")|\(storage.maxBytes)"
    }

    private func binaryArchive(for device: MTLDevice, storage: MetalArchiveStorage?) -> ArchiveRecord? {
        guard let storage else { return nil }
        let key = Self.cacheKey(device: device, storage: storage)
        if let cached = self.entries[key] {
            return cached
        }
        do {
            try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        } catch {
            Self.log.debug("visualizer.metal.archive.dirFailed", ["error": String(reflecting: error)])
            return nil
        }
        let url = MetalArchiveFileStore.archiveFileURL(for: device, storage: storage)
        let manifestURL = url.appendingPathExtension("keys")
        MetalArchiveFileStore.removeStaleArchives(
            in: storage.directory,
            keeping: url,
            manifestURL: manifestURL,
            deviceID: device.registryID
        )
        let archiveExists = MetalArchiveFileStore.prepareArchiveFile(
            at: url,
            manifestURL: manifestURL,
            maxBytes: storage.maxBytes
        )
        return self.makeArchiveArchiveRecord(
            device: device,
            storage: storage,
            url: url,
            manifestURL: manifestURL,
            archiveExists: archiveExists
        )
    }

    private func makeArchiveArchiveRecord(
        device: MTLDevice,
        storage: MetalArchiveStorage,
        url: URL,
        manifestURL: URL,
        archiveExists: Bool
    ) -> ArchiveRecord? {
        let descriptor = MTLBinaryArchiveDescriptor()
        if archiveExists {
            descriptor.url = url
        }
        do {
            let archive = try device.makeBinaryArchive(descriptor: descriptor)
            let persistedKeys = archiveExists ? MetalArchiveFileStore.readPersistedKeys(at: manifestURL) : []
            let entry = ArchiveRecord(
                archive: archive,
                storage: storage,
                url: url,
                manifestURL: manifestURL,
                persistedKeys: persistedKeys
            )
            self.entries[Self.cacheKey(device: device, storage: storage)] = entry
            return entry
        } catch {
            Self.log.debug("visualizer.metal.archive.loadFailed", ["error": String(reflecting: error)])
            MetalArchiveFileStore.removeFileIfPresent(url)
            MetalArchiveFileStore.removeFileIfPresent(manifestURL)
            return self.makeFreshArchive(
                device: device,
                storage: storage,
                url: url,
                manifestURL: manifestURL
            )
        }
    }

    private func makeFreshArchive(
        device: MTLDevice,
        storage: MetalArchiveStorage,
        url: URL,
        manifestURL: URL
    ) -> ArchiveRecord? {
        do {
            let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
            let entry = ArchiveRecord(
                archive: archive,
                storage: storage,
                url: url,
                manifestURL: manifestURL,
                persistedKeys: []
            )
            self.entries[Self.cacheKey(device: device, storage: storage)] = entry
            return entry
        } catch {
            Self.log.debug("visualizer.metal.archive.unavailable", ["error": String(reflecting: error)])
            return nil
        }
    }

    // MARK: - Writing

    private func scheduleArchiveWrite(for entry: ArchiveRecord) {
        guard !entry.persistenceDisabled, !entry.isWriting, !entry.isDiscarded else { return }
        entry.isWriting = true
        let transfer = MetalArchiveTransfer(archive: entry.archive)
        let url = entry.url
        let manifestURL = entry.manifestURL
        let keys = entry.inMemoryKeys
        let maxBytes = entry.storage.maxBytes
        #if DEBUG
            self.pendingWrites += 1
        #endif
        let writeTask = Task.detached(priority: .utility) {
            MetalArchiveFileStore.writeArchive(
                archive: transfer.archive,
                url: url,
                manifestURL: manifestURL,
                keys: keys,
                maxBytes: maxBytes
            )
        }
        Task { @MainActor in
            let result = await writeTask.value
            self.finishArchiveWrite(entry: entry, keys: keys, result: result)
            #if DEBUG
                self.pendingWrites -= 1
            #endif
        }
    }

    private func finishArchiveWrite(
        entry: ArchiveRecord,
        keys: Set<String>,
        result: MetalArchiveWriteResult
    ) {
        entry.isWriting = false
        guard !entry.isDiscarded else {
            MetalArchiveFileStore.removeFileIfPresent(entry.url)
            MetalArchiveFileStore.removeFileIfPresent(entry.manifestURL)
            entry.deferredPipelines.removeAll()
            return
        }
        switch result {
        case .saved:
            entry.persistedKeys = keys
            #if DEBUG
                entry.writeCount += 1
            #endif

        case let .tooLarge(bytes):
            Self.log.warning("visualizer.metal.archive.tooLarge", ["bytes": bytes])
            entry.persistenceDisabled = true
            entry.deferredPipelines.removeAll()
            return

        case let .failed(reason):
            Self.log.warning("visualizer.metal.archive.saveFailed", ["error": reason])
            entry.persistenceDisabled = true
            entry.deferredPipelines.removeAll()
            return
        }
        self.addDeferredPipelines(to: entry)
    }

    private func addDeferredPipelines(to entry: ArchiveRecord) {
        guard !entry.deferredPipelines.isEmpty, !entry.persistenceDisabled, !entry.isDiscarded else { return }
        let deferred = entry.deferredPipelines
        entry.deferredPipelines.removeAll()
        var addedAny = false
        for (key, descriptor) in deferred where !entry.inMemoryKeys.contains(key) {
            do {
                try entry.archive.addRenderPipelineFunctions(descriptor: descriptor)
                entry.inMemoryKeys.insert(key)
                addedAny = true
            } catch {
                Self.log.warning("visualizer.metal.archive.addFailed", [
                    "error": String(reflecting: error),
                ])
            }
        }
        if addedAny {
            self.scheduleArchiveWrite(for: entry)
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
            String(attachment?.writeMask.rawValue ?? 0),
            String(descriptor.rasterSampleCount),
            String(descriptor.depthAttachmentPixelFormat.rawValue),
            String(descriptor.stencilAttachmentPixelFormat.rawValue),
        ]
        return fields.joined(separator: "|")
    }

    #if DEBUG
        /// Waits until all background archive writes finish.
        func waitForWritesForTesting() async {
            while self.pendingWrites > 0 {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        /// Returns how many times this test storage has saved its archive.
        func writeCountForTesting(device: MTLDevice, storage: MetalArchiveStorage) -> Int {
            self.entries[Self.cacheKey(device: device, storage: storage)]?.writeCount ?? 0
        }

        /// Removes in-memory cache entries for a temporary test directory.
        func removeCacheForTesting(directory: URL) {
            let directoryPath = directory.standardizedFileURL.path
            let keys = self.entries.compactMap { key, entry in
                entry.storage.directory.standardizedFileURL.path == directoryPath ? key : nil
            }
            for key in keys {
                self.entries[key] = nil
            }
        }
    #endif
}
