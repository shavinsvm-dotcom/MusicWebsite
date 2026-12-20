import XCTest
@testable import LyricSettleCore

final class RecommendationCoreTests: XCTestCase {
    private func seed(_ id: String, _ artist: String, _ title: String? = nil) -> RecommendationCore.Seed {
        RecommendationCore.Seed(id: id, title: title ?? "Song \(id)", artist: artist)
    }

    func testSeedWeightsOrderAndArtistDedupe() {
        let saved = [seed("a", "Artist A"), seed("b", "Artist B")]
        let playlist = [[seed("b", "Artist B"), seed("c", "Artist C")]]
        let plays = [
            RecommendationCore.Play(seed: seed("c", "Artist C"), count: 9, last: 10),
            RecommendationCore.Play(seed: seed("d", "Artist D"), count: 2, last: 50)
        ]
        let recent = [seed("d", "Artist D"), seed("e", "Artist E")]

        // a: 5; b: 5+3=8; c: 3+5=8 (play count capped at 5); d: 2+1=3; e: 1
        let seeds = RecommendationCore.weightedSeeds(
            saved: saved,
            playlists: playlist,
            plays: plays,
            recent: recent
        )
        // c and b both weigh 8; c has the newer play, so it comes first.
        XCTAssertEqual(seeds.map(\.id), ["c", "b", "a"])
    }

    func testSameArtistGivesOneSeedAndUnknownArtistDoesNotDedupe() {
        let seeds = RecommendationCore.weightedSeeds(
            saved: [
                seed("a1", "Artist A"),
                seed("a2", " Artist A "),
                seed("u1", "Unknown Artist"),
                seed("u2", "unknown artist"),
                seed("u3", ""),
                seed("b1", "Artist B")
            ],
            playlists: [],
            plays: [],
            recent: []
        )
        XCTAssertEqual(seeds.map(\.id), ["a1", "u1", "u2"])
    }

    func testTieBreaksByLastPlay() {
        let seeds = RecommendationCore.weightedSeeds(
            saved: [seed("old", "A"), seed("new", "B")],
            playlists: [],
            plays: [
                RecommendationCore.Play(seed: seed("old", "A"), count: 1, last: 1),
                RecommendationCore.Play(seed: seed("new", "B"), count: 1, last: 2)
            ],
            recent: []
        )
        // Both weigh 5 + 1 = 6; the newer play comes first.
        XCTAssertEqual(seeds.map(\.id), ["new", "old"])
    }

    func testFreshKeysCapAndShareUsedAcrossSections() {
        let known: Set<String> = ["known"]
        let groupA = (0..<20).map { "a\($0)" } + ["known"]
        let groupB = ["a0", "a1", "b0", "b1", "b2"]
        let groups = RecommendationCore.freshKeys(groups: [groupA, groupB], known: known)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].count, 12)
        XCTAssertEqual(groups[0].first, "a0")
        XCTAssertFalse(groups[0].contains("known"))
        XCTAssertEqual(groups[1], ["b0", "b1", "b2"])
    }

    func testMixRoundRobinAndCap() {
        let sectionA = (0..<12).map { "a\($0)" }
        let sectionB = (0..<12).map { "b\($0)" }
        let mixed = RecommendationCore.mix(sections: [sectionA, sectionB])
        XCTAssertEqual(mixed.count, 18)
        XCTAssertEqual(Array(mixed.prefix(4)), ["a0", "b0", "a1", "b1"])
        XCTAssertEqual(mixed.last, "b8")

        XCTAssertEqual(
            RecommendationCore.mix(sections: [["x0", "x1"], ["x0", "y1"]]),
            ["x0", "x1", "y1"]
        )
    }

    func testSectionTitles() {
        XCTAssertEqual(
            RecommendationCore.sectionTitle(seed: seed("1", "Daft Punk")),
            "More like Daft Punk"
        )
        XCTAssertEqual(
            RecommendationCore.sectionTitle(seed: seed("2", "Unknown Artist", "Aerials")),
            "More like “Aerials”"
        )
        XCTAssertEqual(
            RecommendationCore.sectionTitle(seed: seed("3", "  ", "Loud")),
            "More like “Loud”"
        )
    }
}
