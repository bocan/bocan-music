import Foundation
import Persistence
import Testing
@testable import UI

// MARK: - DuplicateReviewViewModelTests

@Suite("Duplicate review grouping")
@MainActor
struct DuplicateReviewViewModelTests {
    private func makeTrack(
        id: Int64,
        title: String? = "Song",
        artistID: Int64? = 1,
        duration: Double = 180
    ) -> Track {
        var track = Track(
            id: id,
            fileURL: "file:///tmp/\(id).flac",
            fileSize: 1024,
            fileMtime: 0,
            fileFormat: "flac",
            duration: duration,
            title: title,
            addedAt: 0,
            updatedAt: 0
        )
        track.artistID = artistID
        return track
    }

    @Test("normalized title and matching artist group tracks, empty titles included")
    func groupsMatchingTracks() throws {
        let tracks = [
            self.makeTrack(id: 1, title: "Song", artistID: 1),
            self.makeTrack(id: 2, title: " song ", artistID: 1),
            self.makeTrack(id: 3, title: nil, artistID: 2),
            self.makeTrack(id: 4, title: "", artistID: 2),
            self.makeTrack(id: 5, title: "Different", artistID: 1),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(
            tracks: tracks,
            artistNames: [1: "Artist", 2: "Other"]
        )
        #expect(groups.count == 2)
        let songGroup = try #require(groups.first)
        #expect(Set(songGroup.tracks.compactMap(\.id)) == [1, 2])
        #expect(songGroup.representativeTitle == "Song")
        #expect(songGroup.representativeArtist == "Artist")
        let unknownGroup = try #require(groups.dropFirst().first)
        #expect(Set(unknownGroup.tracks.compactMap(\.id)) == [3, 4])
        #expect(unknownGroup.representativeTitle == "Unknown")
    }

    @Test("title null bytes no longer create cross-field collisions")
    func nullByteTitlesDoNotCollide() {
        let tracks = [
            self.makeTrack(id: 1, title: "x\u{0}y", artistID: 1),
            self.makeTrack(id: 2, title: "x", artistID: 2),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(
            tracks: tracks,
            artistNames: [1: "z", 2: "y\u{0}z"]
        )
        #expect(groups.isEmpty)
    }

    @Test("canonically equivalent Unicode titles still group")
    func canonicalTitleEquivalence() throws {
        let tracks = [
            self.makeTrack(id: 1, title: "Café", artistID: 1),
            self.makeTrack(id: 2, title: "Cafe\u{0301}", artistID: 1),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(
            tracks: tracks,
            artistNames: [1: "Artist"]
        )
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(Set(group.tracks.compactMap(\.id)) == [1, 2])
    }

    @Test("canonically equivalent artist names group tracks")
    func canonicalArtistEquivalence() throws {
        let tracks = [
            self.makeTrack(id: 1, title: "Song", artistID: 1),
            self.makeTrack(id: 2, title: "Song", artistID: 2),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(
            tracks: tracks,
            artistNames: [1: "Café", 2: "Cafe\u{0301}"]
        )
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(Set(group.tracks.compactMap(\.id)) == [1, 2])
    }

    @Test("duration bucket and missing artist follow the previous rules")
    func durationBucketAndMissingArtist() throws {
        let tracks = [
            self.makeTrack(id: 1, title: "Same", artistID: nil, duration: 10.9),
            self.makeTrack(id: 2, title: " same ", artistID: nil, duration: 10.1),
            self.makeTrack(id: 3, title: "Same", artistID: nil, duration: 11.0),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(tracks: tracks, artistNames: [:])
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(Set(group.tracks.compactMap(\.id)) == [1, 2])
        #expect(group.representativeArtist.isEmpty)
    }

    @Test("groups sort by representative title using localizedCompare")
    func groupSorting() {
        let tracks = [
            self.makeTrack(id: 1, title: "zeta", artistID: 1),
            self.makeTrack(id: 2, title: "zeta", artistID: 1),
            self.makeTrack(id: 3, title: "Alpha", artistID: 1),
            self.makeTrack(id: 4, title: "Alpha", artistID: 1),
        ]
        let groups = DuplicateReviewViewModel.findDuplicates(
            tracks: tracks,
            artistNames: [1: "Artist"]
        )
        #expect(groups.map(\.representativeTitle) == ["Alpha", "zeta"])
    }
}
