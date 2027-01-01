import Foundation
import Testing
@testable import Acoustics

/// Routes the two Wikimedia hosts to their fixtures.
private final class RoutingHTTPClient: HTTPClient, @unchecked Sendable {
    var routes: [String: Data] = [:]
    private(set) var requestedURLs: [URL] = []

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        self.requestedURLs.append(url)
        let key = self.routes.keys.first { url.absoluteString.contains($0) }
        let data = key.flatMap { self.routes[$0] } ?? Data()
        let status = key == nil ? 404 : 200
        return try (data, #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)))
    }
}

@Suite("WikipediaClient (#412)")
struct WikipediaClientTests {
    private func makeClient(_ http: RoutingHTTPClient) -> WikipediaClient {
        WikipediaClient(
            userAgent: "Bocan/test ( https://bocan.app )",
            rateLimiter: RateLimiter(maxRequests: 100, per: 1.0),
            httpClient: http
        )
    }

    private func queryItems(in url: URL) throws -> [String: String] {
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = components.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test("a Wikidata id resolves to the English summary with extract, page URL and thumbnail")
    func wikidataToSummary() async throws {
        let http = RoutingHTTPClient()
        http.routes["wikidata.org/w/api.php"] = Bundle.fixtureData(named: "Fixtures/wikidata_entity.json")
        http.routes["en.wikipedia.org/api/rest_v1/page/summary/The_Beatles"] = Bundle.fixtureData(named: "Fixtures/wikipedia_summary.json")
        let summary = try #require(try await self.makeClient(http).summary(wikidataID: "Q1299"))
        #expect(summary.title == "The Beatles")
        #expect(summary.extract.hasPrefix("The Beatles were an English rock band"))
        #expect(summary.pageURL?.absoluteString == "https://en.wikipedia.org/wiki/The_Beatles")
        #expect(summary.thumbnailURL?.host == "upload.wikimedia.org")
        #expect(http.requestedURLs.count == 2)
        let entityURL = try #require(http.requestedURLs.first)
        #expect(entityURL.path == "/w/api.php")
        #expect(try self.queryItems(in: entityURL) == [
            "action": "wbgetentities",
            "props": "sitelinks",
            "sitefilter": "enwiki",
            "format": "json",
            "ids": "Q1299",
        ])
    }

    @Test("an item without an English sitelink yields nil without a second request")
    func noEnglishArticle() async throws {
        let http = RoutingHTTPClient()
        http
            .routes["ids=Q999"] = Data(
                #"{"entities":{"Q999":{"id":"Q999","sitelinks":{"dewiki":{"site":"dewiki","title":"X"}}}}}"#
                    .utf8
            )
        let summary = try await self.makeClient(http).summary(wikidataID: "Q999")
        #expect(summary == nil)
        #expect(http.requestedURLs.count == 1)
        let entityURL = try #require(http.requestedURLs.first)
        let query = try self.queryItems(in: entityURL)
        #expect(query["ids"] == "Q999")
        #expect(query["sitefilter"] == "enwiki")
    }

    @Test("the Wikidata id is encoded as one query value")
    func wikidataQueryEncodesID() throws {
        let url = try #require(WikipediaClient.wikidataEntityURL(for: "Q1&sitefilter=dewiki"))
        let query = try self.queryItems(in: url)
        #expect(url.host == "www.wikidata.org")
        #expect(url.path == "/w/api.php")
        #expect(query["ids"] == "Q1&sitefilter=dewiki")
        #expect(query["sitefilter"] == "enwiki")
    }
}
