import Foundation
import Testing
@testable import UI

// MARK: - DiscordArtworkResolverTests

@Suite("DiscordArtworkResolver")
struct DiscordArtworkResolverTests {
    private actor RequestLog {
        var urls: [URL] = []

        func append(_ url: URL) {
            self.urls.append(url)
        }

        func all() -> [URL] {
            self.urls
        }
    }

    @Test("prefers stored release MBID on Cover Art Archive and caches hit")
    func prefersStoredReleaseMBID() async {
        let requests = RequestLog()
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release/rel-1/full.jpg",\
        "thumbnails":{"500":"http://coverartarchive.org/release/rel-1/500.jpg"},\
        "front":true,"back":false,"id":12345}]}
        """

        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(caaJSON.utf8), response)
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

        let recorded = await requests.all()
        #expect(recorded.count == 1)
        #expect(recorded[0].host == "coverartarchive.org")
        #expect(recorded[0].path == "/release/rel-1")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("searches MusicBrainz then Cover Art Archive before iTunes")
    func searchesMusicBrainzFirst() async {
        let requests = RequestLog()
        let mbJSON = """
        {"release-groups":[{"id":"rg-42"}]}
        """
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release-group/rg-42/full.jpg",\
        "thumbnails":{"500":"http://coverartarchive.org/release-group/rg-42/500.jpg"},\
        "front":true,"back":false,"id":"67890"}]}
        """

        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            let body: String = url.host == "musicbrainz.org" ? mbJSON : caaJSON
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(body.utf8), response)
        }

        let resolved = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "One More Time"
        )
        #expect(resolved?.absoluteString == "https://coverartarchive.org/release-group/rg-42/500.jpg")

        let recorded = await requests.all()
        #expect(recorded.count == 2)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[1].path == "/release-group/rg-42")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("falls back to iTunes Search when MusicBrainz and CAA miss")
    func fallsBackToITunes() async {
        let requests = RequestLog()
        let mbJSON = """
        {"release-groups":[{"id":"rg-missing"}]}
        """
        let itunesJSON = """
        {"results":[{"artistName":"Daft Punk","collectionName":"Discovery",\
        "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/test/100x100bb.jpg"}]}
        """

        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            if url.host == "musicbrainz.org" {
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(mbJSON.utf8), response)
            }
            if url.host == "coverartarchive.org" {
                let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
                return (Data(), response)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(itunesJSON.utf8), response)
        }

        let first = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "One More Time")
        #expect(first?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/test/600x600bb.jpg")
        let second = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "Aerodynamic")
        #expect(second == first)

        let recorded = await requests.all()
        #expect(recorded.count == 3)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[2].host == "itunes.apple.com")
    }
}
