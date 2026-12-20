import Foundation

/// Pure port of Lilt's `automix.js` plus the small helpers the audio engine
/// needs (gain curves, biquad filters, loudness gain). No UI or audio imports.
public enum Automix {
    public static let analysisVersion = 2
    public static let frame = 1024
    public static let hop = 256
    public static let bins = 64
    public static let beatsPerBar = 4
    public static let minBPM = 65.0
    public static let maxBPM = 190.0
    public static let targetDB = -15.0
    public static let minGain = 0.55
    public static let maxGain = 1.4
    public static let analysisSampleRate = 22_050.0
    public static let analysisCacheLimit = 120
    public static let levelCacheLimit = 400
    public static let curvePoints = 96

    public struct Analysis: Codable, Equatable {
        public var version: Int
        public var bpm: Double
        public var beatPeriod: Double
        public var firstBeat: Double
        public var offset: Double
        public var duration: Double
        public var confidence: Double
        public var key: String?

        public init(
            version: Int = Automix.analysisVersion,
            bpm: Double,
            beatPeriod: Double,
            firstBeat: Double,
            offset: Double,
            duration: Double,
            confidence: Double,
            key: String? = nil
        ) {
            self.version = version
            self.bpm = bpm
            self.beatPeriod = beatPeriod
            self.firstBeat = firstBeat
            self.offset = offset
            self.duration = duration
            self.confidence = confidence
            self.key = key
        }
    }

    public struct BlendPlan: Equatable {
        public var mixStart: Double
        public var mixEnd: Double
        public var blendSeconds: Double
        public var blendBars: Int
        public var blendBeats: Int
        public var inStart: Double
        public var rateB: Double
        public var tempoA: Double
        public var tempoB: Double
        public var rateMatched: Bool

        public init(
            mixStart: Double,
            mixEnd: Double,
            blendSeconds: Double,
            blendBars: Int,
            blendBeats: Int,
            inStart: Double,
            rateB: Double,
            tempoA: Double,
            tempoB: Double,
            rateMatched: Bool
        ) {
            self.mixStart = mixStart
            self.mixEnd = mixEnd
            self.blendSeconds = blendSeconds
            self.blendBars = blendBars
            self.blendBeats = blendBeats
            self.inStart = inStart
            self.rateB = rateB
            self.tempoA = tempoA
            self.tempoB = tempoB
            self.rateMatched = rateMatched
        }
    }

    /// The four blend gain curves from `startBlendPlayback`.
    public struct GainCurves: Equatable {
        public let aHigh: [Double]
        public let aLow: [Double]
        public let bHigh: [Double]
        public let bLow: [Double]
    }

    public static func analysisKey(trackID: String, duration: Double) -> String {
        "\(trackID)|\(Int(duration.rounded()))"
    }

    private static func round(_ value: Double, _ digits: Int) -> Double {
        let p = pow(10.0, Double(digits))
        return (value * p).rounded() / p
    }

    // MARK: Onset envelope

    private static func onsetEnvelope(mono: [Float], sampleRate: Double) -> (odf: [Float], fps: Double) {
        let fps = sampleRate / Double(hop)
        guard mono.count >= frame else { return ([], fps) }
        let count = (mono.count - frame) / hop + 1
        guard count > 8 else { return ([], fps) }

        var energy = [Float](repeating: 0, count: count)
        for f in 0..<count {
            let off = f * hop
            var sum: Float = 0
            for i in 0..<frame {
                let v = mono[off + i]
                sum += v * v
            }
            energy[f] = sum / Float(frame)
        }

        var flux = [Float](repeating: 0, count: count)
        for f in 1..<count {
            let d = energy[f] - energy[f - 1]
            if d > 0 { flux[f] = d }
        }
        guard let maxFlux = flux.max(), maxFlux > 1e-9 else { return ([], fps) }
        var norm = [Float](repeating: 0, count: count)
        for i in 0..<count { norm[i] = flux[i] / maxFlux }

        var smooth = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let a = i > 0 ? norm[i - 1] : 0
            let c = i + 1 < count ? norm[i + 1] : 0
            smooth[i] = (a + 2 * norm[i] + c) / 4
        }

        var prefix = [Double](repeating: 0, count: count + 1)
        for i in 0..<count { prefix[i + 1] = prefix[i] + Double(smooth[i]) }
        let winFrames = max(3, Int((fps * 0.4).rounded()))

        var out = [Float](repeating: 0, count: count)
        var maxOut: Float = 0
        for i in 0..<count {
            let lo = max(0, i - winFrames)
            let hi = min(count, i + winFrames + 1)
            let mean = (prefix[hi] - prefix[lo]) / Double(hi - lo)
            let v = Double(smooth[i]) - mean
            if v > 0 {
                out[i] = Float(v)
                if Float(v) > maxOut { maxOut = Float(v) }
            }
        }
        if maxOut > 1e-9 {
            for i in 0..<count { out[i] /= maxOut }
        }
        return (out, fps)
    }

    // MARK: Comb score

    private struct CombResult {
        var score: Double
        var contrast: Double
        var offsetFrames: Double
    }

    private static func combScore(_ odf: [Float], _ periodFrames: Double) -> CombResult {
        let n = odf.count
        guard n > 0, periodFrames > 0 else {
            return CombResult(score: 0, contrast: 0, offsetFrames: 0)
        }
        var hist = [Double](repeating: 0, count: bins)
        var total = 0.0
        for i in 0..<n {
            let v = Double(odf[i])
            if v <= 0 { continue }
            let ph = (Double(i).truncatingRemainder(dividingBy: periodFrames) + periodFrames)
                .truncatingRemainder(dividingBy: periodFrames)
            var bin = Int((ph / periodFrames * Double(bins)).rounded(.down))
            if bin >= bins { bin = bins - 1 }
            if bin < 0 { bin = 0 }
            hist[bin] += v
            total += v
        }

        var smooth = [Double](repeating: 0, count: bins)
        var best = -1.0
        var bestBin = 0
        for b in 0..<bins {
            smooth[b] = hist[(b + bins - 1) % bins] * 0.25 + hist[b] * 0.5 + hist[(b + 1) % bins] * 0.25
            if smooth[b] > best {
                best = smooth[b]
                bestBin = b
            }
        }
        guard best > 0 else { return CombResult(score: 0, contrast: 0, offsetFrames: 0) }

        let l = smooth[(bestBin + bins - 1) % bins]
        let m = smooth[bestBin]
        let r = smooth[(bestBin + 1) % bins]
        let den = l - 2 * m + r
        let shift = abs(den) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (l - r) / den)) : 0
        let phaseFrac = (Double(bestBin) + 0.5 + shift) / Double(bins)
        let beats = max(1, Double(n) / periodFrames)
        let meanOnBeat = best / beats
        let meanAll = total / Double(max(1, n))
        let wrapped = ((phaseFrac.truncatingRemainder(dividingBy: 1)) + 1)
            .truncatingRemainder(dividingBy: 1)
        return CombResult(
            score: meanOnBeat,
            contrast: meanAll > 0 ? meanOnBeat / meanAll : 0,
            offsetFrames: wrapped * periodFrames
        )
    }

    private static func globalTempo(odf: [Float], fps: Double) -> Double {
        var scores: [(bpm: Double, score: Double)] = []
        var maxScore = 0.0
        // 1251 values from 65.0 to 190.0 in 0.1 steps, computed without drift.
        for step in 0...1250 {
            let bpm = minBPM + Double(step) * 0.1
            if bpm > maxBPM + 1e-9 { break }
            let periodFrames = fps * 60 / bpm
            if periodFrames >= 4 && periodFrames <= Double(odf.count) / 4 {
                let res = combScore(odf, periodFrames)
                scores.append((bpm, res.score))
                if res.score > maxScore { maxScore = res.score }
            }
        }
        guard maxScore > 0 else { return 0 }
        // The slowest bpm within 97% of the best score avoids double-time locks.
        for item in scores where item.score >= maxScore * 0.97 { return item.bpm }
        return 0
    }

    private struct Refined {
        var bpm: Double
        var periodFrames: Double
        var offsetFrames: Double
        var score: Double
        var contrast: Double
    }

    private static func refineTempo(odf: [Float], fps: Double, seedBpm: Double) -> Refined? {
        guard seedBpm > 0 else { return nil }
        var best: Refined?
        // seed - 0.8 ... seed + 0.8 in 0.02 steps, computed without drift.
        for step in 0...80 {
            let bpm = seedBpm - 0.8 + Double(step) * 0.02
            if bpm < minBPM - 8 || bpm > maxBPM + 8 { continue }
            let periodFrames = fps * 60 / bpm
            if periodFrames < 4 || periodFrames > Double(odf.count) / 4 { continue }
            let res = combScore(odf, periodFrames)
            if best == nil || res.score > best!.score {
                best = Refined(
                    bpm: bpm,
                    periodFrames: periodFrames,
                    offsetFrames: res.offsetFrames,
                    score: res.score,
                    contrast: res.contrast
                )
            }
        }
        return best
    }

    private static func firstBeatFrame(odf: [Float], periodFrames: Double, offsetFrames: Double) -> Double {
        guard let maxValue = odf.max() else { return 0 }
        var first = 0
        for i in 1..<odf.count where odf[i] > maxValue * 0.3 {
            first = i
            break
        }
        var k = ((Double(first) - offsetFrames) / periodFrames).rounded()
        if k < 0 { k = 0 }
        return max(0, offsetFrames + k * periodFrames)
    }

    // MARK: Analysis

    public static func analyzeSamples(mono: [Float], sampleRate: Double) -> Analysis? {
        guard !mono.isEmpty, sampleRate > 0, mono.count >= frame * 8 else { return nil }
        let (odf, fps) = onsetEnvelope(mono: mono, sampleRate: sampleRate)
        guard !odf.isEmpty else { return nil }
        let seed = globalTempo(odf: odf, fps: fps)
        guard seed > 0 else { return nil }
        guard let best = refineTempo(odf: odf, fps: fps, seedBpm: seed), best.score > 0 else { return nil }
        let beatFrame = firstBeatFrame(
            odf: odf,
            periodFrames: best.periodFrames,
            offsetFrames: best.offsetFrames
        )
        let bpm = round(best.bpm, 2)
        guard bpm > 0 else { return nil }
        let centerOffset = Double(frame) / (2 * sampleRate)
        return Analysis(
            version: analysisVersion,
            bpm: bpm,
            beatPeriod: 60 / bpm,
            firstBeat: round(beatFrame / fps + centerOffset, 3),
            offset: round(best.offsetFrames / fps + centerOffset, 3),
            duration: Double(mono.count) / sampleRate,
            confidence: round(best.contrast, 2),
            key: nil
        )
    }

    // MARK: Planner

    public static func normalizeBPM(_ bpm: Double) -> Double {
        var value = bpm
        while value > 0 && value < 90 { value *= 2 }
        while value >= 180 { value /= 2 }
        return value
    }

    public static func planBlend(
        a: Analysis?,
        b: Analysis?,
        duration: Double,
        currentTime: Double,
        bars requestedBars: Int = 4
    ) -> BlendPlan? {
        guard let a, let b else { return nil }
        guard a.bpm > 0, b.bpm > 0, a.beatPeriod > 0, b.beatPeriod > 0 else { return nil }
        let duration = duration > 0 ? duration : a.duration
        let current = currentTime.isFinite ? currentTime : 0
        guard duration > 0 else { return nil }

        let pA = a.beatPeriod
        let barDurA = pA * Double(beatsPerBar)
        var bars = max(1, requestedBars)
        var blendSeconds = Double(bars) * barDurA
        if duration < 60 || blendSeconds > duration * 0.3 {
            bars = max(1, bars / 2)
            blendSeconds = Double(bars) * barDurA
        }
        if duration < 24 || blendSeconds > duration - 10 { return nil }

        let firstBar = a.firstBeat > 0 ? a.firstBeat : 0
        var j = ((duration - blendSeconds - firstBar) / barDurA).rounded()
        if j < 1 { j = 1 }
        var mixStart = firstBar + j * barDurA
        if mixStart + blendSeconds > duration - 0.08 {
            j -= 1
            mixStart = firstBar + j * barDurA
        }
        if j < 1 || mixStart <= 0 { return nil }
        let mixEnd = mixStart + blendSeconds
        if mixEnd > duration - 0.05 { return nil }
        if mixStart - current < 0.15 { return nil }

        let normA = normalizeBPM(a.bpm)
        let normB = normalizeBPM(b.bpm)
        let rawRate = normA / normB
        let rateB = max(0.92, min(1.08, rawRate))

        let gridStart = b.offset > 0 ? b.offset : (b.firstBeat > 0 ? b.firstBeat : 0)
        var inStart = max(0, min(gridStart, 8))
        let needed = blendSeconds * rateB + 1.5
        if b.duration > 0 && inStart + needed > b.duration {
            if needed > b.duration { return nil }
            inStart = 0
        }

        return BlendPlan(
            mixStart: mixStart,
            mixEnd: mixEnd,
            blendSeconds: blendSeconds,
            blendBars: bars,
            blendBeats: bars * beatsPerBar,
            inStart: inStart,
            rateB: rateB,
            tempoA: normA,
            tempoB: normB,
            rateMatched: abs(rawRate - rateB) < 1e-6
        )
    }

    // MARK: Blend gain curves

    public static func gainCurves(count: Int = curvePoints) -> GainCurves {
        let n = max(2, count)
        var aHigh: [Double] = []
        var aLow: [Double] = []
        var bHigh: [Double] = []
        var bLow: [Double] = []
        aHigh.reserveCapacity(n)
        aLow.reserveCapacity(n)
        bHigh.reserveCapacity(n)
        bLow.reserveCapacity(n)
        for i in 0..<n {
            let x = Double(i) / Double(n - 1)
            let half = max(0, x - 0.5) * Double.pi
            aHigh.append(pow(cos(x * Double.pi / 2), 4))
            aLow.append(x < 0.5 ? 1 : cos(half))
            bHigh.append(sin(x * Double.pi / 2))
            bLow.append(x < 0.5 ? 0 : sin(half))
        }
        return GainCurves(aHigh: aHigh, aLow: aLow, bHigh: bHigh, bLow: bLow)
    }

    /// Linear interpolation of a sampled curve, clamped at both ends.
    public static func sampleCurve(_ curve: [Double], at x: Double) -> Double {
        guard let first = curve.first else { return 0 }
        guard curve.count > 1 else { return first }
        let clamped = max(0, min(1, x))
        let position = clamped * Double(curve.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(curve.count - 1, lower + 1)
        let fraction = position - Double(lower)
        return curve[lower] + (curve[upper] - curve[lower]) * fraction
    }

    // MARK: Loudness

    /// Gain for a stored loudness in dB toward the -15 dB target.
    public static func targetGain(forDB db: Double?) -> Double {
        guard let db, db.isFinite else { return 1 }
        let gain = pow(10, (targetDB - db) / 20)
        return max(minGain, min(maxGain, gain))
    }

    public static func loudnessDB(sumOfSquares: Double, sampleCount: Int) -> Double? {
        guard sampleCount > 0, sumOfSquares > 0 else { return nil }
        return 10 * log10(sumOfSquares / Double(sampleCount))
    }

    public static func roundedLoudness(_ db: Double) -> Double {
        (db * 10).rounded() / 10
    }

    /// The gain curve of the outgoing track's low-pass sweep filter, in Hz.
    public static func sweepFrequency(
        elapsed: Double,
        curveStart: Double,
        blendSeconds: Double,
        restingHz: Double = 20_000,
        endHz: Double = 320
    ) -> Double {
        guard blendSeconds > 0 else { return restingHz }
        let sweepStart = curveStart + blendSeconds * 0.35
        let sweepEnd = curveStart + blendSeconds * 0.98
        if elapsed <= sweepStart { return restingHz }
        if elapsed >= sweepEnd { return endHz }
        let t = (elapsed - sweepStart) / max(1e-9, sweepEnd - sweepStart)
        return restingHz * pow(endHz / restingHz, t)
    }
}

/// RBJ cookbook biquad, direct form II transposed. Use one instance per channel.
public struct AutomixBiquad: Equatable {
    public var b0 = 1.0
    public var b1 = 0.0
    public var b2 = 0.0
    public var a1 = 0.0
    public var a2 = 0.0
    public var z1 = 0.0
    public var z2 = 0.0

    public init() {}

    public mutating func setLowpass(fc: Double, q: Double, sr: Double) {
        let w0 = 2 * Double.pi * min(max(fc, 10), sr * 0.49) / sr
        let alpha = sin(w0) / (2 * max(q, 0.001))
        let cosw = cos(w0)
        let a0 = 1 + alpha
        b0 = (1 - cosw) / 2 / a0
        b1 = (1 - cosw) / a0
        b2 = b0
        a1 = -2 * cosw / a0
        a2 = (1 - alpha) / a0
    }

    public mutating func setHighpass(fc: Double, q: Double, sr: Double) {
        let w0 = 2 * Double.pi * min(max(fc, 10), sr * 0.49) / sr
        let alpha = sin(w0) / (2 * max(q, 0.001))
        let cosw = cos(w0)
        let a0 = 1 + alpha
        b0 = (1 + cosw) / 2 / a0
        b1 = -(1 + cosw) / a0
        b2 = b0
        a1 = -2 * cosw / a0
        a2 = (1 - alpha) / a0
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }

    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    /// Magnitude response at `frequency` for test checks.
    public func magnitude(at frequency: Double, sampleRate sr: Double) -> Double {
        let w = 2 * Double.pi * frequency / sr
        let cos1 = cos(-w)
        let sin1 = sin(-w)
        let cos2 = cos(-2 * w)
        let sin2 = sin(-2 * w)
        let numReal = b0 + b1 * cos1 + b2 * cos2
        let numImag = b1 * sin1 + b2 * sin2
        let denReal = 1 + a1 * cos1 + a2 * cos2
        let denImag = a1 * sin1 + a2 * sin2
        let num = sqrt(numReal * numReal + numImag * numImag)
        let den = sqrt(denReal * denReal + denImag * denImag)
        return den > 0 ? num / den : 0
    }
}
