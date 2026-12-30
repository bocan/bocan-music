import Foundation
import Testing
@testable import UI

// MARK: - MiniPlayerLayoutBoundsTests

@Suite("Mini Player and Visualizer layout bounds")
struct MiniPlayerLayoutBoundsTests {
    private var uiSourcesURL: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent("Sources/UI")
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOf: self.uiSourcesURL.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("MarqueeText clips scrolling text inside an overlay and constrains hit testing")
    func marqueeClipsInOverlay() throws {
        let marquee = try self.source("Common/MarqueeText.swift")
        #expect(marquee.contains(".overlay(alignment: .leading)"))
        #expect(marquee.contains(".clipped()"))
        #expect(marquee.contains(".contentShape(Rectangle())"))
    }

    @Test("MiniPlayerCompact keeps the title column level with the trailing balance")
    func compactTitleStaysBalanced() throws {
        let miniCompact = try self.source("MiniPlayer/MiniPlayerCompact.swift")
        #expect(
            !miniCompact.contains(".layoutPriority(-1)"),
            "a lower-priority title column collapses to its minimum and truncates even a short title"
        )
    }

    @Test("MiniPlayerSquare contains scaledToFill artwork inside a clipped overlay")
    func squareArtworkContainedInBounds() throws {
        let miniSquare = try self.source("MiniPlayer/MiniPlayerSquare.swift")
        #expect(miniSquare.contains("Color.clear"))
        #expect(miniSquare.contains(".overlay {"))
        #expect(miniSquare.contains(".clipped()"))
    }

    @Test("VisualizerPane docks controls at bottom clear of NowPlayingOverlay")
    func visualizerControlsDockAtBottom() throws {
        let visualizer = try self.source("Visualizers/VisualizerPane.swift")
        #expect(visualizer.contains("alignment: .bottom"))
        #expect(!visualizer.contains("alignment: .topTrailing"))
    }
}
