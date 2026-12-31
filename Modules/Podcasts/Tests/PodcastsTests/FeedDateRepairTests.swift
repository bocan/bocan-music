import Foundation
import Testing
@testable import Podcasts

// MARK: - Helpers

private func feedWith(dateElement: String) -> Data {
    let xml = """
    <rss version="2.0"><channel><title>t</title><item><title>e</title>\(dateElement)</item></channel></rss>
    """
    return Data(xml.utf8)
}

private func dateOutcome(_ dateElement: String) -> FeedDateRepair.Outcome? {
    FeedDateRepair().repair(feedWith(dateElement: dateElement))
}

// MARK: - FeedDateRepairTests

@Suite("FeedDateRepair")
struct FeedDateRepairTests {
    // MARK: - Month shortening

    @Test("Shortens long month names and Sept on ASCII word boundaries")
    func shorteningMonths() {
        #expect(FeedDateRepair.shorteningMonths(in: "01 September 2024") == "01 Sep 2024")
        #expect(FeedDateRepair.shorteningMonths(in: "01 Sept 2024") == "01 Sep 2024")
        #expect(
            FeedDateRepair.shorteningMonths(in: "January February March April June July August October November December")
                == "Jan Feb Mar Apr Jun Jul Aug Oct Nov Dec"
        )
        #expect(FeedDateRepair.shorteningMonths(in: "january") == "Jan")
        #expect(FeedDateRepair.shorteningMonths(in: "01 May 2024") == "01 May 2024")
        #expect(FeedDateRepair.shorteningMonths(in: "Septemberish") == "Septemberish")
        #expect(FeedDateRepair.shorteningMonths(in: "Sept_2024") == "Sept_2024")
        #expect(FeedDateRepair.shorteningMonths(in: "Caf\u{E9} January") == "Caf\u{E9} Jan")
    }

    // MARK: - Date-only parsing

    @Test("Parses date-only shapes to midnight UTC")
    func dateOnlyShapes() throws {
        let expected = Date(timeIntervalSince1970: 1_717_200_000)
        #expect(FeedDateRepair.dateOnly("2024-06-01") == expected)
        #expect(FeedDateRepair.dateOnly("Sat, 01 Jun 2024") == expected)
        #expect(FeedDateRepair.dateOnly("01 Jun 2024") == expected)
        #expect(FeedDateRepair.dateOnly("Jun 1, 2024") == expected)
        let shortened = FeedDateRepair.shorteningMonths(in: "Sun, 01 September 2024")
        let rewritten = FeedDateRepair.dateOnly(shortened)
        let date = try #require(rewritten)
        #expect(FeedDateRepair.formatISO8601GMT(date) == "2024-09-01T00:00:00Z")
    }

    @Test("Date-only parser accepts leap days and rejects impossible dates")
    func dateOnlyValidation() throws {
        let leap = try #require(FeedDateRepair.dateOnly("2024-02-29"))
        #expect(FeedDateRepair.formatISO8601GMT(leap) == "2024-02-29T00:00:00Z")
        #expect(FeedDateRepair.dateOnly("2023-02-29") == nil)
        #expect(FeedDateRepair.dateOnly("2024-04-31") == nil)
        #expect(FeedDateRepair.dateOnly("2024-13-01") == nil)
        #expect(FeedDateRepair.dateOnly("2024-00-10") == nil)
        #expect(FeedDateRepair.dateOnly("2024-01-00") == nil)
        #expect(FeedDateRepair.dateOnly("0000-01-01") == nil)
    }

    @Test("Date formatting handles dates before 1970")
    func dateBeforeEpoch() throws {
        let date = try #require(FeedDateRepair.dateOnly("1969-12-31"))
        #expect(date == Date(timeIntervalSince1970: -86400))
        #expect(FeedDateRepair.formatISO8601GMT(date) == "1969-12-31T00:00:00Z")
    }

    // MARK: - Repair outcomes

    @Test("Rewrites a date with attributes, dropping the attributes with the old value")
    func rewritesElementWithAttributes() throws {
        let outcome = try #require(dateOutcome("<pubDate foo=\"bar\">01 Sept 2024</pubDate>"))
        #expect(outcome.rewritten == 1)
        #expect(outcome.dropped == 0)
        let text = try #require(String(data: outcome.data, encoding: .utf8))
        #expect(text.contains("<pubDate>2024-09-01T00:00:00Z</pubDate>"))
    }

    @Test("Rewrites a CDATA date after trimming surrounding whitespace")
    func rewritesCDATA() throws {
        let outcome = try #require(dateOutcome("<pubDate><![CDATA[ 01 Sept 2024 ]]></pubDate>"))
        #expect(outcome.rewritten == 1)
        #expect(outcome.dropped == 0)
        let text = try #require(String(data: outcome.data, encoding: .utf8))
        #expect(text.contains("<pubDate>2024-09-01T00:00:00Z</pubDate>"))
        #expect(!text.contains("<![CDATA["))
    }

    @Test("Rewrites repeated occurrences of the same bad date")
    func rewritesRepeatedValue() throws {
        let data = feedWith(
            dateElement: "<pubDate>01 Sept 2024</pubDate><pubDate>01 Sept 2024</pubDate>"
        )
        let outcome = try #require(FeedDateRepair().repair(data))
        #expect(outcome.rewritten == 2)
        #expect(outcome.dropped == 0)
        let text = try #require(String(data: outcome.data, encoding: .utf8))
        #expect(text.components(separatedBy: "2024-09-01T00:00:00Z").count == 3)
    }

    @Test("Drops an unreadable date element but keeps its item")
    func dropsUnreadableElement() throws {
        let outcome = try #require(dateOutcome("<pubDate>32/13/2024</pubDate>"))
        #expect(outcome.rewritten == 0)
        #expect(outcome.dropped == 1)
        let text = try #require(String(data: outcome.data, encoding: .utf8))
        #expect(!text.contains("<pubDate>"))
        #expect(text.contains("<title>e</title>"))
    }

    @Test("Leaves readable dates untouched")
    func keepsReadableDate() {
        #expect(dateOutcome("<pubDate>Mon, 01 Jan 2024 10:00:00 GMT</pubDate>") == nil)
    }

    @Test("Date element names must end at the tag boundary")
    func rejectsPrefixOnlyElementName() {
        #expect(dateOutcome("<pubDateFoo>01 Sept 2024</pubDateFoo>") == nil)
    }

    @Test("Rewrites Atom updated elements")
    func rewritesAtomUpdated() throws {
        let outcome = try #require(dateOutcome("<updated>01 Sept 2024</updated>"))
        #expect(outcome.rewritten == 1)
        let text = try #require(String(data: outcome.data, encoding: .utf8))
        #expect(text.contains("<updated>2024-09-01T00:00:00Z</updated>"))
    }

    @Test("Returns nil when the feed has no date elements")
    func noDateElements() {
        #expect(FeedDateRepair().repair(Data("<rss><channel></channel></rss>".utf8)) == nil)
    }
}
