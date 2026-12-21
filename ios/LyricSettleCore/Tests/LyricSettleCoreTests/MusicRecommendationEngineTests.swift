import XCTest
@testable import LyricSettleCore

final class MusicRecommendationEngineTests: XCTestCase {
    func testPopularityCountsListenersSortsAndTieBreaksByID() {
        let contexts = [
            MusicRecommendationEngine.Context(id: "c1", songs: ["b", "a", "c"]),
            MusicRecommendationEngine.Context(id: "c2", songs: ["b", "a"])
        ]
        let listeners = MusicRecommendationEngine.songListeners(contexts)

        let ranked = MusicRecommendationEngine.popularity(listeners: listeners)
        XCTAssertEqual(ranked.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(ranked.map(\.score), [2, 2, 1])

        let limited = MusicRecommendationEngine.popularity(
            listeners: listeners,
            excluding: ["a"],
            limit: 10
        )
        XCTAssertEqual(limited.map(\.id), ["b", "c"])
        XCTAssertEqual(
            MusicRecommendationEngine.popularity(listeners: listeners, limit: 1).map(\.id),
            ["a"]
        )
    }

    func testItemSimilarityUsesJaccardAverageOverUserSongs() {
        let listeners: [String: Set<String>] = [
            "u1": ["c1", "c2"],
            "u2": ["c2", "c3"],
            "x": ["c1", "c2"],
            "y": ["c1"],
            "z": ["c9"]
        ]
        let ranked = MusicRecommendationEngine.itemSimilarity(
            userSongs: ["u1", "u2"],
            candidates: ["z", "y", "x", "u1", "u2"],
            listeners: listeners
        )
        // x: (1 + 1/3) / 2 = 0.6667; y: (1/2 + 0) / 2 = 0.25; z: 0 (dropped).
        XCTAssertEqual(ranked.map(\.id), ["x", "y"])
        XCTAssertEqual(ranked[0].score, 2.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(ranked[1].score, 0.25, accuracy: 1e-9)

        let limited = MusicRecommendationEngine.itemSimilarity(
            userSongs: ["u1", "u2"],
            candidates: ["y", "x"],
            listeners: listeners,
            limit: 1
        )
        XCTAssertEqual(limited.map(\.id), ["x"])
    }

    func testJaccardHandlesEmptyAndDisjointSets() {
        XCTAssertEqual(MusicRecommendationEngine.jaccard([], ["a"]), 0)
        XCTAssertEqual(MusicRecommendationEngine.jaccard(["a"], ["b"]), 0)
        XCTAssertEqual(MusicRecommendationEngine.jaccard(["a", "b"], ["b", "c"]), 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(MusicRecommendationEngine.jaccard(["a", "b"], ["a", "b"]), 1)
    }

    func testSVDGroupsSongsThatShareListeners() {
        let contexts = [
            MusicRecommendationEngine.Context(id: "c1", songs: ["seed", "near", "mid"]),
            MusicRecommendationEngine.Context(id: "c2", songs: ["near", "other"]),
            MusicRecommendationEngine.Context(id: "c3", songs: ["far", "else"]),
            MusicRecommendationEngine.Context(id: "c4", songs: ["far", "else2"])
        ]
        let factors = MusicRecommendationEngine.svdItemFactors(
            contexts: contexts,
            itemIDs: ["seed", "near", "far", "mid"],
            components: 3
        )
        let seed = try! XCTUnwrap(factors["seed"])
        let near = try! XCTUnwrap(factors["near"])
        let far = try! XCTUnwrap(factors["far"])
        let mid = try! XCTUnwrap(factors["mid"])

        // `near` shares context c1 with `seed`; `far` shares nothing.
        XCTAssertGreaterThan(MusicRecommendationEngine.cosine(near, seed), 0.3)
        XCTAssertGreaterThan(MusicRecommendationEngine.cosine(mid, seed), 0)
        XCTAssertEqual(MusicRecommendationEngine.cosine(far, seed), 0, accuracy: 0.05)
    }

    func testBPRArtistModelRanksCooccurringArtistFirst() {
        let contexts = [
            MusicRecommendationEngine.Context(id: "c1", songs: [], artists: ["Alpha", "Beta"]),
            MusicRecommendationEngine.Context(id: "c2", songs: [], artists: ["Alpha", "Beta"]),
            MusicRecommendationEngine.Context(id: "c3", songs: [], artists: ["Alpha", "Beta"]),
            MusicRecommendationEngine.Context(id: "c4", songs: [], artists: ["Gamma", "Delta"]),
            MusicRecommendationEngine.Context(id: "c5", songs: [], artists: ["Gamma", "Delta"]),
            MusicRecommendationEngine.Context(id: "c6", songs: [], artists: ["Gamma", "Delta"])
        ]
        let model = MusicRecommendationEngine.ArtistModel.train(contexts: contexts)
        XCTAssertGreaterThan(model.artistCount, 0)
        let ranked = model.ranked(liking: "Alpha", limit: 3)
        XCTAssertEqual(ranked.first?.artist, "Beta")
        XCTAssertFalse(ranked.contains { $0.artist.lowercased() == "alpha" })
        XCTAssertGreaterThan(model.score("Beta", liking: "Alpha"), model.score("Gamma", liking: "Alpha"))

        let similar = MusicRecommendationEngine.similarArtists(
            to: ["Alpha"],
            contexts: contexts,
            limit: 2
        )
        XCTAssertFalse(similar.isEmpty)
        XCTAssertFalse(similar.contains { $0.lowercased() == "alpha" })
        XCTAssertLessThanOrEqual(similar.count, 2)
    }

    func testBPRModelIsEmptyWithoutEnoughArtists() {
        let one = [MusicRecommendationEngine.Context(id: "c1", songs: [], artists: ["Solo"])]
        XCTAssertEqual(MusicRecommendationEngine.ArtistModel.train(contexts: one).artistCount, 0)
        let none = [MusicRecommendationEngine.Context(id: "c1", songs: [], artists: ["", "Unknown Artist"])]
        XCTAssertEqual(MusicRecommendationEngine.ArtistModel.train(contexts: none).artistCount, 0)
        XCTAssertTrue(MusicRecommendationEngine.similarArtists(to: ["Solo"], contexts: one).isEmpty)
    }

    func testRecommendBlendsSignalsAndExcludesKnownSongs() {
        let contexts = [
            MusicRecommendationEngine.Context(
                id: "saved",
                songs: ["u1", "u2"],
                artists: ["Artist A", "Artist B"]
            ),
            MusicRecommendationEngine.Context(
                id: "pool:0",
                songs: ["u1", "strong", "weak"],
                artists: ["Artist A", "Artist D", "Artist C"]
            ),
            MusicRecommendationEngine.Context(
                id: "pool:1",
                songs: ["u1", "strong"],
                artists: ["Artist A", "Artist D"]
            )
        ]
        let candidates = [
            MusicRecommendationEngine.Candidate(
                id: "weak",
                artist: "Artist C",
                pool: 0,
                position: 2,
                poolSize: 3
            ),
            MusicRecommendationEngine.Candidate(
                id: "strong",
                artist: "Artist D",
                pool: 0,
                position: 1,
                poolSize: 3
            ),
            MusicRecommendationEngine.Candidate(
                id: "u2",
                artist: "Artist B",
                pool: 0,
                position: 0,
                poolSize: 3
            )
        ]
        let result = MusicRecommendationEngine.recommend(
            userSongs: ["u1", "u2"],
            seedArtists: ["Artist A"],
            candidates: candidates,
            contexts: contexts,
            excluding: ["u1", "u2"]
        )

        let strong = result.scores["strong"] ?? 0
        let weak = result.scores["weak"] ?? 0
        XCTAssertGreaterThan(strong, weak)
        XCTAssertEqual(result.scores.values.max() ?? 0, 1, accuracy: 1e-9)
        XCTAssertNil(result.scores["u2"])
        XCTAssertNil(result.scores["u1"])
        // `strong` is in two pools, `weak` in one.
        XCTAssertEqual(result.popularSongs.first, "strong")
        XCTAssertEqual(result.popularity["strong"], 1)
        XCTAssertEqual(result.popularity["weak"], 0.5)
        // Both share the seed's pool, so item similarity finds both.
        XCTAssertGreaterThan(result.itemSimilarity["strong"] ?? 0, 0)
        XCTAssertGreaterThan(result.itemSimilarity["weak"] ?? 0, 0)
    }

    func testRecommendHandlesEmptyInputAndUnknownArtist() {
        let empty = MusicRecommendationEngine.recommend(
            userSongs: [],
            seedArtists: [],
            candidates: [],
            contexts: []
        )
        XCTAssertTrue(empty.scores.isEmpty)
        XCTAssertTrue(empty.popularSongs.isEmpty)

        let contexts = [
            MusicRecommendationEngine.Context(id: "p", songs: ["only"], artists: ["Unknown Artist"])
        ]
        let candidate = MusicRecommendationEngine.Candidate(
            id: "only",
            artist: "Unknown Artist",
            pool: 0,
            position: 0,
            poolSize: 1
        )
        let result = MusicRecommendationEngine.recommend(
            userSongs: [],
            seedArtists: [],
            candidates: [candidate],
            contexts: contexts
        )
        XCTAssertEqual(result.scores["only"], 1)
        XCTAssertEqual(result.popularSongs, ["only"])
        XCTAssertEqual(result.artistAffinity["only"] ?? 0, 0)
    }

    func testPositionPriorBreaksTiesWhenOtherSignalsAreEqual() {
        // Two candidates in the same pool share every context, so only the
        // pool position can separate them.
        let contexts = [
            MusicRecommendationEngine.Context(id: "pool:0", songs: ["top", "low"], artists: [])
        ]
        let candidates = [
            MusicRecommendationEngine.Candidate(id: "low", artist: "", pool: 0, position: 1, poolSize: 2),
            MusicRecommendationEngine.Candidate(id: "top", artist: "", pool: 0, position: 0, poolSize: 2)
        ]
        let result = MusicRecommendationEngine.recommend(
            userSongs: [],
            seedArtists: [],
            candidates: candidates,
            contexts: contexts
        )
        XCTAssertGreaterThan(result.scores["top"] ?? 0, result.scores["low"] ?? 0)
        XCTAssertEqual(result.scores["top"] ?? 0, 1, accuracy: 1e-9)
    }
}
