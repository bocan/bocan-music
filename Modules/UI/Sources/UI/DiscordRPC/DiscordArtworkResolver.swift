import Foundation
import Library
import Observability

// MARK: - DiscordArtworkResolver

/// Resolves public HTTPS album cover URLs via MusicBrainz and Cover Art Archive
/// first, falling back to the iTunes Search API when no cover is found, so
/// Discord can render album artwork (Discord IPC cannot accept local file bytes).
///
/// Results (both hits and misses) are cached in memory per MBID or album/track
/// key so each album is queried at most once per app session.
public actor DiscordArtworkResolver {
    public enum CachedLookup: Sendable, Equatable {
        case hit(URL)
        case miss
        case uncached
    }

    private enum CacheEntry: Sendable {
        case hit(URL)
        case miss
    }

    private static let maxCacheEntries = 256
    private static let caaBaseURL = URL(string: "https://coverartarchive.org/")!
    private static let mbSearchURL = "https://musicbrainz.org/ws/2/release-group"
    private let dataFetcher: @Sendable (URL) async throws -> (Data, URLResponse)
    private let log = AppLogger.make(.ui)
    private var cache: [String: CacheEntry] = [:]

    /// Creates a resolver using `dataFetcher` for MusicBrainz, CAA, and iTunes requests.
    public init(
        dataFetcher: @escaping @Sendable (URL) async throws -> (Data, URLResponse) = { url in
            var request = URLRequest(url: url, timeoutInterval: 3.5)
            request.setValue(UserAgent.string, forHTTPHeaderField: "User-Agent")
            return try await URLSession.shared.data(for: request)
        }
    ) {
        self.dataFetcher = dataFetcher
    }

    /// Instant cache probe so presence pushes never wait on the network.
    public func cachedArtworkURL(
        artist: String,
        album: String,
        title: String,
        releaseID: String? = nil,
        releaseGroupID: String? = nil
    ) -> CachedLookup {
        guard let key = Self.cacheKey(
            artist: artist,
            album: album,
            title: title,
            releaseID: releaseID,
            releaseGroupID: releaseGroupID
        ) else {
            return .miss
        }
        switch self.cache[key] {
        case let .hit(url):
            return .hit(url)

        case .miss:
            return .miss

        case nil:
            return .uncached
        }
    }

    /// Returns a cached or freshly resolved HTTPS artwork URL via Cover Art
    /// Archive (stored MBIDs, then MusicBrainz release-group search) and falls
    /// back to iTunes Search (600x600 when available).
    public func resolveArtworkURL(
        artist: String,
        album: String,
        title: String,
        releaseID: String? = nil,
        releaseGroupID: String? = nil
    ) async -> URL? {
        guard let key = Self.cacheKey(
            artist: artist,
            album: album,
            title: title,
            releaseID: releaseID,
            releaseGroupID: releaseGroupID
        ) else {
            return nil
        }
        switch self.cache[key] {
        case let .hit(url):
            return url

        case .miss:
            return nil

        case nil:
            break
        }

        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReleaseID = Self.cleanedID(releaseID)
        let cleanReleaseGroupID = Self.cleanedID(releaseGroupID)

        if let resolved = await self.resolveViaMusicBrainzAndCAA(
            artist: cleanArtist,
            album: cleanAlbum,
            releaseID: cleanReleaseID,
            releaseGroupID: cleanReleaseGroupID
        ) {
            self.store(.hit(resolved), for: key)
            return resolved
        }

        if let resolved = await self.resolveViaITunes(
            artist: cleanArtist,
            album: cleanAlbum,
            title: cleanTitle
        ) {
            self.store(.hit(resolved), for: key)
            return resolved
        }

        self.store(.miss, for: key)
        return nil
    }

    // MARK: - MusicBrainz & Cover Art Archive

    private func resolveViaMusicBrainzAndCAA(
        artist: String,
        album: String,
        releaseID: String?,
        releaseGroupID: String?
    ) async -> URL? {
        // 1. Exact Cover Art Archive lookup by stored release MBID.
        if let releaseID {
            let url = Self.caaBaseURL
                .appendingPathComponent("release")
                .appendingPathComponent(releaseID)
            if let cover = await self.fetchCAAArtworkURL(from: url) {
                return cover
            }
        }

        // 2. Exact Cover Art Archive lookup by stored release-group MBID.
        if let releaseGroupID {
            let url = Self.caaBaseURL
                .appendingPathComponent("release-group")
                .appendingPathComponent(releaseGroupID)
            if let cover = await self.fetchCAAArtworkURL(from: url) {
                return cover
            }
        }

        // 3. MusicBrainz release-group search -> Cover Art Archive.
        guard !album.isEmpty else { return nil }
        let candidates = await self.searchMusicBrainzReleaseGroupIDs(artist: artist, album: album)
        for id in candidates.prefix(2) {
            let url = Self.caaBaseURL
                .appendingPathComponent("release-group")
                .appendingPathComponent(id)
            if let cover = await self.fetchCAAArtworkURL(from: url) {
                return cover
            }
        }
        return nil
    }

    private func fetchCAAArtworkURL(from url: URL) async -> URL? {
        do {
            let (data, response) = try await self.dataFetcher(url)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                self.log.debug("discord.rpc.caa_http", ["status": http.statusCode, "path": url.path])
                return nil
            }
            let index = try JSONDecoder().decode(CAAIndex.self, from: data)
            let image = index.images.first(where: \.front) ?? index.images.first
            guard let rawURL = image?.thumbnailURL ?? image?.imageURL else {
                return nil
            }
            return Self.upgradeToHTTPS(rawURL)
        } catch {
            self.log.debug("discord.rpc.caa_failed", ["path": url.path, "error": String(reflecting: error)])
            return nil
        }
    }

    private func searchMusicBrainzReleaseGroupIDs(artist: String, album: String) async -> [String] {
        let escapedAlbum = Self.escapeLucene(album)
        var query = "releasegroup:\"\(escapedAlbum)\""
        if !artist.isEmpty {
            let escapedArtist = Self.escapeLucene(artist)
            query += " AND artist:\"\(escapedArtist)\""
        }

        var components = URLComponents(string: Self.mbSearchURL)
        components?.queryItems = [
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "3"),
            URLQueryItem(name: "query", value: query),
        ]
        guard let url = components?.url else { return [] }

        do {
            let (data, response) = try await self.dataFetcher(url)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                self.log.debug("discord.rpc.mb_http", ["status": http.statusCode])
                return []
            }
            let decoded = try JSONDecoder().decode(MBReleaseGroupSearchResponse.self, from: data)
            return decoded.releaseGroups.compactMap { Self.cleanedID($0.id) }
        } catch {
            self.log.debug("discord.rpc.mb_failed", ["error": String(reflecting: error)])
            return []
        }
    }

    // MARK: - iTunes Fallback

    private func resolveViaITunes(artist: String, album: String, title: String) async -> URL? {
        let entity = album.isEmpty ? "song" : "album"
        let termParts = album.isEmpty ? [artist, title] : [artist, album]
        let term = termParts.filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return nil }

        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "term", value: term),
        ]
        guard let url = components?.url else { return nil }

        do {
            let (data, response) = try await self.dataFetcher(url)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                self.log.debug("discord.rpc.artwork_http", ["status": http.statusCode])
                return nil
            }
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            return Self.selectBestArtworkURL(
                from: decoded.results,
                artist: artist,
                album: album
            )
        } catch {
            self.log.debug("discord.rpc.artwork_failed", ["error": String(reflecting: error)])
            return nil
        }
    }

    // MARK: - Helpers

    private func store(_ entry: CacheEntry, for key: String) {
        if self.cache.count >= Self.maxCacheEntries {
            self.cache.removeAll(keepingCapacity: true)
        }
        self.cache[key] = entry
    }

    private static func cleanedID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func cacheKey(
        artist: String,
        album: String,
        title: String,
        releaseID: String?,
        releaseGroupID: String?
    ) -> String? {
        if let releaseID = cleanedID(releaseID) {
            return "mb-release:\(releaseID.lowercased())"
        }
        if let releaseGroupID = Self.cleanedID(releaseGroupID) {
            return "mb-rg:\(releaseGroupID.lowercased())"
        }
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let secondary = cleanAlbum.isEmpty ? cleanTitle : cleanAlbum
        guard !cleanArtist.isEmpty || !secondary.isEmpty else { return nil }
        return "meta:\(cleanArtist)|\(secondary)"
    }

    private static func escapeLucene(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func upgradeToHTTPS(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if components.scheme?.lowercased() == "http" {
            components.scheme = "https"
        }
        guard let upgraded = components.url, upgraded.scheme?.lowercased() == "https" else {
            return nil
        }
        return upgraded
    }

    private static func selectBestArtworkURL(
        from results: [ITunesSearchItem],
        artist: String,
        album: String
    ) -> URL? {
        guard !results.isEmpty else { return nil }
        let targetArtist = artist.lowercased()
        let targetAlbum = album.lowercased()

        let preferred = results.first { item in
            let itemArtist = (item.artistName ?? "").lowercased()
            let itemAlbum = (item.collectionName ?? "").lowercased()
            let artistMatches = targetArtist.isEmpty || itemArtist.contains(targetArtist) || targetArtist.contains(itemArtist)
            let albumMatches = targetAlbum.isEmpty || itemAlbum.contains(targetAlbum) || targetAlbum.contains(itemAlbum)
            return artistMatches && albumMatches && item.artworkUrl100 != nil
        } ?? results.first { $0.artworkUrl100 != nil }

        guard let rawURL = preferred?.artworkUrl100 else { return nil }
        let upgraded = rawURL.replacingOccurrences(of: "100x100bb", with: "600x600bb")
        guard let url = URL(string: upgraded), url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url
    }
}

private struct MBReleaseGroupSearchResponse: Decodable {
    let releaseGroups: [MBReleaseGroup]

    enum CodingKeys: String, CodingKey {
        case releaseGroups = "release-groups"
    }
}

private struct MBReleaseGroup: Decodable {
    let id: String
}

private struct ITunesSearchResponse: Decodable {
    let results: [ITunesSearchItem]
}

private struct ITunesSearchItem: Decodable {
    let artistName: String?
    let collectionName: String?
    let artworkUrl100: String?
}
