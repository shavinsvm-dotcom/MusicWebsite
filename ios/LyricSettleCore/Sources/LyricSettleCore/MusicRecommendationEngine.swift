import Foundation

/// On-device port of the Music-Recommendation-Engine-Project recommender
/// (https://github.com/Music-Recommendation-Engine-Project/Music-Recommendation-Engine).
///
/// The original works on a `user_id` / `song_id` table. The app has one
/// listener, so each listening context (saved songs, recent history, play
/// history, each playlist and each catalogue seed pool) acts as one listener
/// row of the same matrix. The models from the project run on that matrix:
///
/// - Popularity: number of listeners of each song, sorted by score (high to
///   low), then by song id (low to high).
/// - Item similarity collaborative filtering: Jaccard index of the listener
///   sets of two songs, averaged over the listener's own songs.
/// - SVD: truncated SVD of the listener-song matrix, then cosine similarity
///   between song factors.
/// - BPR: artist factors and biases learned by Bayesian personalised ranking
///   with negative sampling and scored as `factor · seed factor + bias`, like
///   the project's deployed `find_similar_artists` model.
///
/// The four signals and the candidate's place in its seed pool are blended
/// into one 0...1 score.
public enum MusicRecommendationEngine {

    // MARK: Inputs

    /// One listening context: the app's stand-in for a "listener" row.
    public struct Context: Equatable, Sendable {
        public var id: String
        public var songs: [String]
        public var artists: [String]

        public init(id: String, songs: [String], artists: [String] = []) {
            self.id = id
            self.songs = songs
            self.artists = artists
        }
    }

    /// One fresh song a catalogue pool offered.
    public struct Candidate: Equatable, Sendable {
        public var id: String
        public var artist: String
        /// Index of the catalogue pool that found the song.
        public var pool: Int
        /// Place in that pool, 0 is the top result.
        public var position: Int
        public var poolSize: Int

        public init(
            id: String,
            artist: String,
            pool: Int,
            position: Int,
            poolSize: Int
        ) {
            self.id = id
            self.artist = artist
            self.pool = pool
            self.position = position
            self.poolSize = poolSize
        }
    }

    public struct Weights: Equatable, Sendable {
        public var itemSimilarity: Double
        public var svd: Double
        public var artist: Double
        public var popularity: Double
        public var position: Double

        public init(
            itemSimilarity: Double = 0.36,
            svd: Double = 0.24,
            artist: Double = 0.22,
            popularity: Double = 0.10,
            position: Double = 0.08
        ) {
            self.itemSimilarity = itemSimilarity
            self.svd = svd
            self.artist = artist
            self.popularity = popularity
            self.position = position
        }
    }

    public struct Result: Equatable, Sendable {
        /// Blended score per candidate id, normalized so the top is 1.
        public var scores: [String: Double]
        /// Model parts, each normalized so its top is 1.
        public var itemSimilarity: [String: Double]
        public var svdSimilarity: [String: Double]
        public var artistAffinity: [String: Double]
        public var popularity: [String: Double]
        /// Fresh candidates ranked by the popularity model.
        public var popularSongs: [String]
    }

    /// Bounds that keep every model fast on a phone, even with a huge
    /// library: songs per context, user songs, SVD contexts, artists per
    /// context, artist vocabulary and library artist contexts.
    public static let maxContextSongs = 60
    public static let maxUserSongs = 400
    public static let maxSVDLibraryContexts = 4
    public static let maxSVDPoolContexts = 8
    public static let maxArtistsPerContext = 40
    public static let maxArtistVocabulary = 150
    public static let maxLibraryArtistContexts = 12
    public static let maxPoolArtistContexts = 16

    // MARK: Text helpers

    public static func normalizedArtist(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    static func isUnknownArtist(_ normalized: String) -> Bool {
        normalized.isEmpty || normalized == "unknown artist" || normalized == "unknown"
    }

    // MARK: Matrix helpers

    /// Listener set of every song: the ids of the contexts that hold it.
    public static func songListeners(_ contexts: [Context]) -> [String: Set<String>] {
        var map: [String: Set<String>] = [:]
        for context in contexts {
            for song in Set(context.songs) {
                map[song, default: []].insert(context.id)
            }
        }
        return map
    }

    /// Jaccard index of two listener sets, the co-occurrence value used by
    /// `item_similarity_recommender_py`.
    public static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let shared = a.intersection(b).count
        guard shared > 0 else { return 0 }
        return Double(shared) / Double(a.union(b).count)
    }

    private static func cappedContexts(_ contexts: [Context]) -> [Context] {
        contexts.compactMap { context in
            let songs = Array(context.songs.prefix(maxContextSongs))
            guard !songs.isEmpty else { return nil }
            return Context(id: context.id, songs: songs, artists: context.artists)
        }
    }

    private static func normalize(_ raw: [String: Double]) -> [String: Double] {
        let maxValue = raw.values.max() ?? 0
        guard maxValue > 0 else { return raw.mapValues { _ in 0 } }
        return raw.mapValues { max(0, $0) / maxValue }
    }

    // MARK: Popularity model

    /// Port of `popularity_recommender_py`: one point per listener of a song,
    /// sorted by score (high to low), then song id (low to high).
    public static func popularity(
        listeners: [String: Set<String>],
        excluding: Set<String> = [],
        limit: Int = 10
    ) -> [(id: String, score: Double)] {
        listeners
            .filter { !excluding.contains($0.key) && !$0.value.isEmpty }
            .map { (id: $0.key, score: Double($0.value.count)) }
            .sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.id < b.id
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    // MARK: Item similarity model

    /// Port of `item_similarity_recommender_py`: Jaccard index between each of
    /// the user's songs and a candidate, averaged over the user's songs.
    public static func itemSimilarity(
        userSongs: [String],
        candidates: [String],
        listeners: [String: Set<String>],
        excluding: Set<String> = [],
        limit: Int = 10
    ) -> [(id: String, score: Double)] {
        let userSets = userSongs.compactMap { listeners[$0] }
        guard !userSets.isEmpty, !userSongs.isEmpty else { return [] }
        let userSet = Set(userSongs)
        var out: [(id: String, score: Double)] = []
        for candidate in candidates {
            if excluding.contains(candidate) || userSet.contains(candidate) { continue }
            guard let set = listeners[candidate], !set.isEmpty else { continue }
            var sum = 0.0
            for listenerSet in userSets {
                sum += jaccard(listenerSet, set)
            }
            let score = sum / Double(userSongs.count)
            if score > 0 { out.append((id: candidate, score: score)) }
        }
        out.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.id < b.id
        }
        return Array(out.prefix(max(0, limit)))
    }

    // MARK: SVD model

    /// Item factor vectors from a truncated SVD of the binary listener-song
    /// matrix. Power iteration finds the largest eigenvectors of the song-song
    /// Gram matrix; each item vector is scaled by the square root of the
    /// eigenvalue, which is its singular value.
    public static func svdItemFactors(
        contexts: [Context],
        itemIDs: [String],
        components: Int = 6,
        iterations: Int = 24
    ) -> [String: [Double]] {
        let items = Array(Set(itemIDs)).sorted()
        let n = items.count
        guard n > 0, components > 0 else { return [:] }

        var index: [String: Int] = [:]
        index.reserveCapacity(n)
        for (i, item) in items.enumerated() { index[item] = i }

        // Sparse Gram matrix: gram[i][j] is the number of listeners that hold
        // both song i and song j.
        var gram: [[Int: Double]] = Array(repeating: [:], count: n)
        for context in contexts {
            var seen = Set<Int>()
            var rows: [Int] = []
            for song in context.songs {
                guard let i = index[song], seen.insert(i).inserted else { continue }
                rows.append(i)
            }
            guard !rows.isEmpty else { continue }
            for i in rows {
                for j in rows {
                    gram[i][j, default: 0] += 1
                }
            }
        }

        func multiply(_ vector: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: n)
            for i in 0..<n where !gram[i].isEmpty {
                var sum = 0.0
                for (j, value) in gram[i] {
                    sum += value * vector[j]
                }
                out[i] = sum
            }
            return out
        }

        func dot(_ a: [Double], _ b: [Double]) -> Double {
            var sum = 0.0
            for i in 0..<a.count { sum += a[i] * b[i] }
            return sum
        }

        var vectors: [[Double]] = []
        var singularValues: [Double] = []

        for component in 0..<components {
            var v = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let x = sin(Double(i + 1) * (12.9898 + Double(component) * 4.1414)) * 43758.5453
                v[i] = (x - floor(x)) - 0.5
            }
            for previous in vectors {
                let projection = dot(v, previous)
                if projection != 0 {
                    for i in 0..<n { v[i] -= projection * previous[i] }
                }
            }
            let length = sqrt(dot(v, v))
            guard length > 1e-9 else { continue }
            for i in 0..<n { v[i] /= length }

            var eigenvalue = 0.0
            for _ in 0..<max(1, iterations) {
                var w = multiply(v)
                for previous in vectors {
                    let projection = dot(w, previous)
                    if projection != 0 {
                        for i in 0..<n { w[i] -= projection * previous[i] }
                    }
                }
                let norm = sqrt(dot(w, w))
                if norm < 1e-9 {
                    eigenvalue = 0
                    break
                }
                for i in 0..<n { w[i] /= norm }
                v = w
                eigenvalue = norm
            }
            guard eigenvalue > 1e-8 else { continue }
            vectors.append(v)
            singularValues.append(sqrt(eigenvalue))
        }

        guard !vectors.isEmpty else { return [:] }
        var factors: [String: [Double]] = [:]
        factors.reserveCapacity(n)
        for i in 0..<n {
            var factor = [Double](repeating: 0, count: vectors.count)
            for c in 0..<vectors.count {
                factor[c] = vectors[c][i] * singularValues[c]
            }
            factors[items[i]] = factor
        }
        return factors
    }

    public static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var ab = 0.0
        var aa = 0.0
        var bb = 0.0
        for i in 0..<a.count {
            ab += a[i] * b[i]
            aa += a[i] * a[i]
            bb += b[i] * b[i]
        }
        guard aa > 1e-12, bb > 1e-12 else { return 0 }
        return ab / sqrt(aa * bb)
    }

    // MARK: BPR artist model

    /// Bayesian personalised ranking model for artists. Training learns one
    /// factor vector per artist plus a bias, with a factor vector per context
    /// as the "user" side of the ranking loss. Like the project's deployed
    /// model, inference uses only item factors and biases:
    /// `score(candidate, seed) = candidateFactor · seedFactor + candidateBias`.
    public struct ArtistModel: Sendable {
        let keys: [String]
        let display: [String: String]
        let itemFactors: [[Double]]
        let biases: [Double]
        let index: [String: Int]

        public static let empty = ArtistModel(
            keys: [],
            display: [:],
            itemFactors: [],
            biases: [],
            index: [:]
        )

        public var artistCount: Int { keys.count }

        /// Artists ranked against `seed`, high score first. The seed itself
        /// is skipped, like the web app that drops the queried artist.
        public func ranked(
            liking seed: String,
            limit: Int,
            excluding: Set<String> = []
        ) -> [(artist: String, score: Double)] {
            let key = MusicRecommendationEngine.normalizedArtist(seed)
            guard let seedIndex = index[key], limit > 0 else { return [] }
            let seedVector = itemFactors[seedIndex]
            var out: [(artist: String, score: Double)] = []
            for (i, other) in keys.enumerated() {
                if other == key || excluding.contains(other) { continue }
                let vector = itemFactors[i]
                var score = biases[i]
                for k in 0..<vector.count {
                    score += vector[k] * seedVector[k]
                }
                out.append((artist: display[other] ?? other, score: score))
            }
            out.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.artist.lowercased() < b.artist.lowercased()
            }
            return Array(out.prefix(limit))
        }

        /// `factor · seed factor + bias`, the project's endpoint formula.
        public func score(_ artist: String, liking seed: String) -> Double {
            let a = MusicRecommendationEngine.normalizedArtist(artist)
            let s = MusicRecommendationEngine.normalizedArtist(seed)
            guard let ai = index[a], let si = index[s] else { return 0 }
            var score = biases[ai]
            let av = itemFactors[ai]
            let sv = itemFactors[si]
            for k in 0..<av.count {
                score += av[k] * sv[k]
            }
            return score
        }

        public func contains(_ artist: String) -> Bool {
            index[MusicRecommendationEngine.normalizedArtist(artist)] != nil
        }

        public static func train(
            contexts: [Context],
            dimension: Int = 8,
            epochs: Int = 40,
            learningRate: Double = 0.05,
            regularization: Double = 0.01,
            negativesPerPositive: Int = 2
        ) -> ArtistModel {
            // Cap the work: up to 12 library contexts and 16 pool contexts,
            // 40 artists per context and the 150 most frequent artists.
            var display: [String: String] = [:]
            var frequency: [String: Int] = [:]
            var rawRows: [[String]] = []
            var libraryRows = 0
            var poolRows = 0
            for context in contexts {
                let isPool = context.id.hasPrefix("pool:")
                if isPool {
                    guard poolRows < MusicRecommendationEngine.maxPoolArtistContexts else { continue }
                } else {
                    guard libraryRows < MusicRecommendationEngine.maxLibraryArtistContexts else { continue }
                }
                var seen = Set<String>()
                var row: [String] = []
                for raw in context.artists {
                    let key = MusicRecommendationEngine.normalizedArtist(raw)
                    guard !MusicRecommendationEngine.isUnknownArtist(key),
                          seen.insert(key).inserted
                    else { continue }
                    if display[key] == nil {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        display[key] = trimmed.isEmpty ? key : trimmed
                    }
                    frequency[key, default: 0] += 1
                    row.append(key)
                    if row.count >= MusicRecommendationEngine.maxArtistsPerContext { break }
                }
                guard !row.isEmpty else { continue }
                rawRows.append(row)
                if isPool { poolRows += 1 } else { libraryRows += 1 }
            }
            guard rawRows.count >= 2 else { return .empty }

            let keys = frequency.keys.sorted { a, b in
                let fa = frequency[a] ?? 0
                let fb = frequency[b] ?? 0
                if fa != fb { return fa > fb }
                return a < b
            }
            .prefix(MusicRecommendationEngine.maxArtistVocabulary)
            .sorted()
            let n = keys.count
            guard n >= 2 else { return .empty }

            var index: [String: Int] = [:]
            index.reserveCapacity(n)
            for (i, key) in keys.enumerated() { index[key] = i }

            let rows: [[Int]] = rawRows.compactMap { row in
                let mapped = row.compactMap { index[$0] }
                return mapped.isEmpty ? nil : mapped
            }
            guard !rows.isEmpty else { return .empty }

            let dim = max(1, dimension)
            var rng = SplitMix64(seed: 0x5EED_1234_ABCD_9876)
            func randomFactor() -> [Double] {
                (0..<dim).map { _ in (rng.unit() - 0.5) * 0.2 }
            }
            var item = (0..<n).map { _ in randomFactor() }
            var contextFactors = rows.map { _ in randomFactor() }
            var biases = [Double](repeating: 0, count: n)
            let rowSets = rows.map { Set($0) }
            var updates = 0

            for _ in 0..<max(0, epochs) {
                for (rowIndex, row) in rows.enumerated() {
                    let rowSet = rowSets[rowIndex]
                    for p in row {
                        var sampled = 0
                        var attempts = 0
                        while sampled < negativesPerPositive && attempts < 16 {
                            attempts += 1
                            let q = Int(rng.next() % UInt64(n))
                            if q == p || rowSet.contains(q) { continue }
                            sampled += 1

                            let u = contextFactors[rowIndex]
                            var x = biases[p] - biases[q]
                            for k in 0..<dim {
                                x += u[k] * (item[p][k] - item[q][k])
                            }
                            let sigmoid = 1.0 / (1.0 + exp(-x))
                            let gradient = 1.0 - sigmoid

                            for k in 0..<dim {
                                let fp = item[p][k]
                                let fq = item[q][k]
                                let uk = u[k]
                                item[p][k] += learningRate * (gradient * uk - regularization * fp)
                                item[q][k] += learningRate * (-gradient * uk - regularization * fq)
                                contextFactors[rowIndex][k] += learningRate
                                    * (gradient * (fp - fq) - regularization * uk)
                            }
                            biases[p] += learningRate * (gradient - regularization * biases[p])
                            biases[q] += learningRate * (-gradient - regularization * biases[q])
                            updates += 1
                        }
                    }
                }
            }

            guard updates > 0 else { return .empty }
            return ArtistModel(
                keys: keys,
                display: display,
                itemFactors: item,
                biases: biases,
                index: index
            )
        }
    }

    /// Similar artists for the user's seed artists from the BPR artist model.
    /// The seeds are always left out, like the web app that drops the first
    /// row of the `find_similar_artists` answer.
    public static func similarArtists(
        to seeds: [String],
        contexts: [Context],
        limit: Int = 2,
        excluding: Set<String> = []
    ) -> [String] {
        let model = ArtistModel.train(contexts: contexts)
        guard model.artistCount > 0, limit > 0 else { return [] }
        let excluded = Set(excluding.map(normalizedArtist))
            .union(seeds.map(normalizedArtist))
            .filter { !$0.isEmpty }
            .reduce(into: Set<String>()) { $0.insert($1) }
        var out: [String] = []
        var seen = Set<String>()
        let cap = limit * max(1, seeds.count)
        for seed in seeds {
            for item in model.ranked(liking: seed, limit: limit, excluding: excluded) {
                guard item.score > 0 else { continue }
                let key = normalizedArtist(item.artist)
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                out.append(item.artist)
                if out.count >= cap { return out }
            }
        }
        return out
    }

    // MARK: Blend

    public static func recommend(
        userSongs: [String],
        seedArtists: [String],
        candidates: [Candidate],
        contexts: [Context],
        excluding: Set<String> = [],
        weights: Weights = Weights(),
        popularLimit: Int = 10,
        svdComponents: Int = 6
    ) -> Result {
        let baskets = cappedContexts(contexts)
        let listeners = songListeners(baskets)

        // Fresh, de-duplicated candidates in first-seen order.
        var fresh: [Candidate] = []
        var seenCandidate = Set<String>()
        for candidate in candidates where !excluding.contains(candidate.id) {
            if seenCandidate.insert(candidate.id).inserted {
                fresh.append(candidate)
            }
        }
        guard !fresh.isEmpty else {
            return Result(
                scores: [:],
                itemSimilarity: [:],
                svdSimilarity: [:],
                artistAffinity: [:],
                popularity: [:],
                popularSongs: []
            )
        }
        let candidateIDs = fresh.map(\.id)
        let freshSet = Set(candidateIDs)
        // User songs in caller order (seeds first), capped and unique.
        var seenUser = Set<String>()
        var uniqueUserSongs: [String] = []
        for song in userSongs where seenUser.insert(song).inserted {
            uniqueUserSongs.append(song)
            if uniqueUserSongs.count >= maxUserSongs { break }
        }
        // Only songs that sit in at least one context carry signal; the rest
        // have a zero Jaccard and zero factors, so skipping them is free.
        let activeUserSongs = uniqueUserSongs.filter { listeners[$0] != nil }

        // 1. Popularity model.
        let popular = popularity(
            listeners: listeners,
            excluding: excluding,
            limit: candidateIDs.count
        )
        var popularityCounts: [String: Double] = [:]
        for item in popular where freshSet.contains(item.id) {
            popularityCounts[item.id] = item.score
        }
        let popularityNorm = normalize(popularityCounts)

        // 2. Item-similarity collaborative filtering.
        var rawItem: [String: Double] = [:]
        if !activeUserSongs.isEmpty {
            for item in itemSimilarity(
                userSongs: activeUserSongs,
                candidates: candidateIDs,
                listeners: listeners,
                excluding: excluding,
                limit: candidateIDs.count
            ) {
                rawItem[item.id] = item.score
            }
        }
        let itemNorm = normalize(rawItem)

        // 3. SVD with cosine similarity. Only a bounded set of contexts feeds
        // the matrix (pool contexts plus the first library contexts), so the
        // factorization stays fast on a phone.
        var svdBaskets: [Context] = []
        var svdLibraryCount = 0
        var svdPoolCount = 0
        for context in baskets {
            if context.id.hasPrefix("pool:") {
                guard svdPoolCount < maxSVDPoolContexts else { continue }
                svdPoolCount += 1
            } else {
                guard svdLibraryCount < maxSVDLibraryContexts else { continue }
                svdLibraryCount += 1
            }
            svdBaskets.append(context)
        }
        let matrixItems = Set(svdBaskets.flatMap(\.songs))
            .union(activeUserSongs)
            .union(candidateIDs)
        let factors = svdItemFactors(
            contexts: svdBaskets,
            itemIDs: Array(matrixItems),
            components: svdComponents
        )
        let userFactors: [[Double]] = activeUserSongs.compactMap { song in
            guard let factor = factors[song] else { return nil }
            var norm = 0.0
            for value in factor { norm += value * value }
            return norm > 1e-12 ? factor : nil
        }
        var rawSVD: [String: Double] = [:]
        if !userFactors.isEmpty {
            let divisor = Double(activeUserSongs.count)
            for id in candidateIDs {
                guard let factor = factors[id] else { continue }
                var sum = 0.0
                for userFactor in userFactors {
                    let value = cosine(factor, userFactor)
                    if value > 0 { sum += value }
                }
                if sum > 0 { rawSVD[id] = sum / divisor }
            }
        }
        let svdNorm = normalize(rawSVD)

        // 4. BPR artist model.
        let artistModel = ArtistModel.train(contexts: baskets)
        let normalizedSeeds = Array(
            Set(seedArtists.map(normalizedArtist).filter { !isUnknownArtist($0) })
        ).sorted()
        var rawArtist: [String: Double] = [:]
        if artistModel.artistCount > 0, !normalizedSeeds.isEmpty {
            for candidate in fresh {
                let key = normalizedArtist(candidate.artist)
                guard !isUnknownArtist(key) else { continue }
                var best = 0.0
                for seed in normalizedSeeds {
                    best = max(best, artistModel.score(candidate.artist, liking: seed))
                }
                if best > 0 { rawArtist[candidate.id] = best }
            }
        }
        let artistNorm = normalize(rawArtist)

        // 5. Blend all signals with the place in the seed pool.
        var scores: [String: Double] = [:]
        for candidate in fresh {
            let positionScore: Double
            if candidate.poolSize > 1 {
                positionScore = max(0, 1 - Double(candidate.position) / Double(candidate.poolSize - 1))
            } else {
                positionScore = 1
            }
            let blended = weights.itemSimilarity * (itemNorm[candidate.id] ?? 0)
                + weights.svd * (svdNorm[candidate.id] ?? 0)
                + weights.artist * (artistNorm[candidate.id] ?? 0)
                + weights.popularity * (popularityNorm[candidate.id] ?? 0)
                + weights.position * positionScore
            scores[candidate.id] = max(0, blended)
        }
        scores = normalize(scores)

        // Popularity list: listener count first, then the blended score so a
        // tie is not just alphabetical by a random provider id.
        let popularRanked = fresh
            .filter { (popularityCounts[$0.id] ?? 0) > 0 }
            .sorted { a, b in
                let countA = popularityCounts[a.id] ?? 0
                let countB = popularityCounts[b.id] ?? 0
                if countA != countB { return countA > countB }
                let scoreA = scores[a.id] ?? 0
                let scoreB = scores[b.id] ?? 0
                if scoreA != scoreB { return scoreA > scoreB }
                if a.position != b.position { return a.position < b.position }
                return a.id < b.id
            }
        let popularSongs = Array(
            popularRanked.prefix(max(0, popularLimit)).map(\.id)
        )

        return Result(
            scores: scores,
            itemSimilarity: itemNorm,
            svdSimilarity: svdNorm,
            artistAffinity: artistNorm,
            popularity: popularityNorm,
            popularSongs: popularSongs
        )
    }
}

/// Small deterministic random generator (SplitMix64) so BPR training gives
/// the same model on every launch and in tests.
private struct SplitMix64 {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double {
        Double(next() >> 11) / Double(UInt64(1) << 53)
    }
}
