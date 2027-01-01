import Foundation
import Observability
import Persistence

/// Builds the `/v1/ping` and `/v1/manifest` routes, wired to the live
/// `sync_meta` server id and generation. ADR-067 assembles these with the
/// pairing and file routes into the running server.
enum ManifestRoutes {
    static func routes(
        builder: ManifestBuilder,
        profileRepository: SyncProfileRepository,
        syncMeta: SyncMetaRepository,
        serverName: @escaping @Sendable () -> String,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> [Router.Route] {
        [
            Router.Route("GET", "/v1/ping", auth: .anyTLS) { _, _ in
                // A ping that cannot read the identity answers 500. Answering
                // 200 with an empty id and generation 0 tells the phone it is
                // talking to a different Mac that has never changed (#485).
                let serverId: String
                let generation: Int
                do {
                    serverId = try await syncMeta.serverId()
                    generation = try await syncMeta.generation()
                } catch {
                    AppLogger.make(.sync).error("sync.ping.identityUnavailable", [
                        "error": String(reflecting: error),
                    ])
                    return .error(.internal, message: "Server identity unavailable", status: 500)
                }
                let escaped = serverId
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let json = "{\"protocolVersion\":1,\"serverId\":\"\(escaped)\",\"generation\":\(generation)}"
                return .json(data: Data(json.utf8))
            },
            Router.Route("GET", "/v1/manifest", auth: .paired) { request, _ in
                do {
                    let document = await Self.loadDocument(profileRepository)
                    let serverId = try await syncMeta.serverId()
                    let generation = try await syncMeta.generation()
                    // Scope `manifest` so its DTO tree (~7–40 MB) is freed BEFORE
                    // Gzip compression runs on the serialized JSON bytes.
                    let data: Data
                    do {
                        let manifest = try await builder.build(
                            profile: document.profile,
                            serverId: serverId,
                            serverName: serverName(),
                            generation: generation,
                            generatedAt: now(),
                            transcode: document.transcode
                        )
                        data = try JSONEncoder().encode(manifest)
                    }
                    // Gzip the manifest when the client asks for it (protocol s7).
                    if request.header("accept-encoding")?.lowercased().contains("gzip") == true,
                       let gzipped = Gzip.compress(data) {
                        return HttpResponse(
                            status: 200,
                            headers: ["content-type": "application/json", "content-encoding": "gzip"],
                            body: gzipped
                        )
                    }
                    return .json(data: data)
                } catch {
                    return .error(.internal, message: "Manifest unavailable", status: 500)
                }
            },
        ]
    }

    /// The persisted profile document (selection plus transcode settings), or
    /// the default. Decoding handles legacy bare-profile blobs (ADR-088).
    static func loadDocument(_ repository: SyncProfileRepository) async -> SyncProfileDocument {
        do {
            return try await SyncProfileDocument.decode(repository.profileJSON())
        } catch {
            AppLogger.make(.sync).warning("sync.profile.read.failed", [
                "error": String(reflecting: error),
            ])
            return .default
        }
    }

    /// The persisted profile, or the default (everything, podcasts included).
    static func loadProfile(_ repository: SyncProfileRepository) async -> SyncProfile {
        await self.loadDocument(repository).profile
    }
}
