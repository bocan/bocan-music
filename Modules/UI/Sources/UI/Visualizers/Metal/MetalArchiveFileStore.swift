import Foundation
import Metal
import Observability

/// Result of a background archive serialization.
enum MetalArchiveWriteResult: Sendable {
    case saved
    case tooLarge(bytes: Int)
    case failed(reason: String)
}

/// Nonisolated file operations for the Metal binary archive cache.
enum MetalArchiveFileStore {
    private static let log = AppLogger.make(.ui)
    private static let archiveFormatVersion = "2"
    private static let compilerOptionTag = "math-fast"

    /// Returns the versioned on-disk URL for an archive and device.
    static func archiveFileURL(for device: MTLDevice, storage: MetalArchiveStorage) -> URL {
        let platformTag = storage.versionTag.map { Self.sanitize($0) } ?? Self.osVersionTag()
        let name = [
            "bocan",
            "v\(Self.archiveFormatVersion)",
            Self.appVersionTag(),
            Self.shaderRevision,
            Self.compilerOptionTag,
            platformTag,
            "\(device.registryID).metallib",
        ].joined(separator: "-")
        return storage.directory.appendingPathComponent(name)
    }

    /// Checks that the archive exists and is within the size cap.
    static func prepareArchiveFile(at url: URL, manifestURL: URL, maxBytes: Int) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else {
            Self.removeFileIfPresent(manifestURL)
            return false
        }
        if let size = Self.fileSize(at: url), size > maxBytes {
            self.log.warning("visualizer.metal.archive.tooLarge", ["bytes": size])
            Self.removeFileIfPresent(url)
            Self.removeFileIfPresent(manifestURL)
            return false
        }
        return true
    }

    /// Reads the pipeline keys stored in the archive manifest.
    static func readPersistedKeys(at manifestURL: URL) -> Set<String> {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return [] }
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

    /// Removes older archives, manifests, and temp files for one device.
    static func removeStaleArchives(
        in directory: URL,
        keeping currentURL: URL,
        manifestURL currentManifestURL: URL,
        deviceID: UInt64
    ) {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            self.log.debug("visualizer.metal.archive.listFailed", ["error": String(reflecting: error)])
            return
        }
        let archiveSuffix = "-\(deviceID).metallib"
        let manifestSuffix = "-\(deviceID).metallib.keys"
        for url in entries {
            let name = url.lastPathComponent
            let isStaleTemp = name.hasPrefix(".bocan-")
                && name.contains("-\(deviceID).metallib.")
                && name.hasSuffix(".tmp")
            let isStaleArchive = name.hasPrefix("bocan-")
                && name != currentURL.lastPathComponent
                && name != currentManifestURL.lastPathComponent
                && (name.hasSuffix(archiveSuffix) || name.hasSuffix(manifestSuffix))
            guard isStaleTemp || isStaleArchive else { continue }
            Self.removeFileIfPresent(url)
        }
    }

    /// Removes a cache or temporary file if it exists.
    static func removeFileIfPresent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            self.log.debug("visualizer.metal.archive.removeFailed", ["error": String(reflecting: error)])
        }
    }

    /// Returns the size of a file, or nil if it cannot be read.
    static func fileSize(at url: URL) -> Int? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes[.size] as? NSNumber)?.intValue
        } catch {
            self.log.debug("visualizer.metal.archive.statFailed", ["error": String(reflecting: error)])
            return nil
        }
    }

    /// Serializes an archive to a temporary file and atomically moves it in place.
    static func writeArchive(
        archive: MTLBinaryArchive,
        url: URL,
        manifestURL: URL,
        keys: Set<String>,
        maxBytes: Int
    ) -> MetalArchiveWriteResult {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer {
            Self.removeFileIfPresent(tempURL)
        }
        do {
            try archive.serialize(to: tempURL)
            guard let size = Self.fileSize(at: tempURL) else {
                return .failed(reason: "archive file size unavailable")
            }
            if size > maxBytes {
                return .tooLarge(bytes: size)
            }
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: url)
            }
            try keys.sorted().joined(separator: "\n").write(
                to: manifestURL,
                atomically: true,
                encoding: .utf8
            )
            return .saved
        } catch {
            return .failed(reason: String(reflecting: error))
        }
    }

    private static func appVersionTag() -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?[kCFBundleVersionKey as String] as? String ?? "0"
        return Self.sanitize("\(short)-\(build)")
    }

    private static func osVersionTag() -> String {
        self.sanitize(ProcessInfo.processInfo.operatingSystemVersionString)
    }

    private static func sanitize(_ value: String) -> String {
        String(value.map { character in
            character.isLetter || character.isNumber || character == "." || character == "-" ? character : "_"
        })
    }

    private static let shaderRevision: String = {
        let urls = Bundle.module.urls(forResourcesWithExtension: "metal", subdirectory: "Shaders") ?? []
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ data: Data) {
            for byte in data {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01B3
            }
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            mix(Data(url.lastPathComponent.utf8))
            if let data = FileManager.default.contents(atPath: url.path) {
                mix(data)
            }
        }
        return String(hash, radix: 16)
    }()
}
