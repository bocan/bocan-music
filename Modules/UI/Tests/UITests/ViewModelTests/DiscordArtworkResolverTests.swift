import Acoustics
import Foundation
import Library
import Testing
@testable import UI

// MARK: - DiscordArtworkResolverTests

@Suite("DiscordArtworkResolver", .serialized)
struct DiscordArtworkResolverTests {
    private final class RequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URL] = []

        func record(_ url: URL) {
            self.lock.lock()
            self.stored.append(url)
            self.lock.unlock()
        }

        func urls() -> [URL] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.stored
        }
    }

    private struct StubHTTPClient: HTTPClient {
        let recorder: RequestRecorder
        let handler: @Sendable (URL) -> (Data, Int)

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            guard let url = request.url else { throw URLError(.badURL) }
            self.recorder.record(url)
            let (data, status) = self.handler(url)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            ) else {
                throw URLError(.badServerResponse)
            }
            return (data, response)
        }
    }

    private final class StubURLProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Data, Int))?

        override static func canInit(with request: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let handler = Self.handler, let url = self.request.url else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (data, status) = handler(self.request)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            ) else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeCoverArtClient() -> CoverArtArchiveClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return CoverArtArchiveClient(session: URLSession(configuration: configuration))
    }

    private func makeMusicBrainzClient(recorder: RequestRecorder, body: @escaping @Sendable (URL) -> (Data, Int)) -> MusicBrainzClient {
        MusicBrainzClient(
            userAgent: "Bocan/test ( https://bocan.app )",
            rateLimiter: RateLimiter(maxRequests: 100, per: 1.0),
            httpClient: StubHTTPClient(recorder: recorder, handler: body)
        )
    }

    @Test("prefers stored release MBID on Cover Art Archive and caches hit")
    func prefersStoredReleaseMBID() async {
        let requests = RequestRecorder()
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release/rel-1/full.jpg",\
        "thumbnails":{"500":"http://coverartarchive.org/release/rel-1/500.jpg"},\
        "front":true,"back":false,"id":12345}]}
        """
        StubURLProtocol.handler = { request in
            if let url = request.url { requests.record(url) }
            return (Data(caaJSON.utf8), 200)
        }
        defer { StubURLProtocol.handler = nil }

        let musicBrainz = self.makeMusicBrainzClient(recorder: requests) { _ in
            (Data(), 500)
        }
        let resolver = DiscordArtworkResolver(
            musicBrainz: musicBrainz,
            coverArt: self.makeCoverArtClient()
        ) { url in
            requests.record(url)
            throw URLError(.badServerResponse)
        }

        let first = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "One More Time",
            releaseID: "rel-1"
        )
        #expect(first?.absoluteString == "https://coverartarchive.org/release/rel-1/500.jpg")
        let second = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "Aerodynamic",
            releaseID: "rel-1"
        )
        #expect(second == first)

        let recorded = requests.urls()
        #expect(recorded.count == 1)
        #expect(recorded[0].host == "coverartarchive.org")
        #expect(recorded[0].path == "/release/rel-1")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("searches MusicBrainz through the shared client then Cover Art Archive before iTunes")
    func searchesMusicBrainzFirst() async {
        let requests = RequestRecorder()
        let mbJSON = """
        {"release-groups":[{"id":"rg-42"}]}
        """
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release-group/rg-42/full.jpg",\
        "thumbnails":{"500":"http://coverartarchive.org/release-group/rg-42/500.jpg"},\
        "front":true,"back":false,"id":"67890"}]}
        """
        StubURLProtocol.handler = { request in
            if let url = request.url { requests.record(url) }
            return (Data(caaJSON.utf8), 200)
        }
        defer { StubURLProtocol.handler = nil }

        let musicBrainz = self.makeMusicBrainzClient(recorder: requests) { _ in
            (Data(mbJSON.utf8), 200)
        }
        let resolver = DiscordArtworkResolver(
            musicBrainz: musicBrainz,
            coverArt: self.makeCoverArtClient()
        ) { url in
            requests.record(url)
            throw URLError(.badServerResponse)
        }

        let resolved = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "One More Time"
        )
        #expect(resolved?.absoluteString == "https://coverartarchive.org/release-group/rg-42/500.jpg")

        let recorded = requests.urls()
        #expect(recorded.count == 2)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[0].path == "/ws/2/release-group")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[1].path == "/release-group/rg-42")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("falls back to iTunes Search when MusicBrainz and CAA miss")
    func fallsBackToITunes() async {
        let requests = RequestRecorder()
        let mbJSON = """
        {"release-groups":[{"id":"rg-missing"}]}
        """
        let itunesJSON = """
        {"results":[{"artistName":"Daft Punk","collectionName":"Discovery",\
        "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/test/100x100bb.jpg"}]}
        """
        StubURLProtocol.handler = { request in
            if let url = request.url { requests.record(url) }
            return (Data(), 404)
        }
        defer { StubURLProtocol.handler = nil }

        let musicBrainz = self.makeMusicBrainzClient(recorder: requests) { _ in
            (Data(mbJSON.utf8), 200)
        }
        let resolver = DiscordArtworkResolver(
            musicBrainz: musicBrainz,
            coverArt: self.makeCoverArtClient()
        ) { url in
            requests.record(url)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ) else {
                throw URLError(.badServerResponse)
            }
            return (Data(itunesJSON.utf8), response)
        }

        let first = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "One More Time")
        #expect(first?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/test/600x600bb.jpg")
        let second = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "Aerodynamic")
        #expect(second == first)

        let recorded = requests.urls()
        #expect(recorded.count == 3)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[2].host == "itunes.apple.com")
    }
}
