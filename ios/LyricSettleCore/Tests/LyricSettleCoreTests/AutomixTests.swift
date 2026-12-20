import XCTest
@testable import LyricSettleCore

final class AutomixTests: XCTestCase {
    private let sampleRate = 22_050.0

    /// Builds a click track: a short decaying noise burst on every beat. The
    /// first beat of each 4/4 bar is accented so a half-time grid fits worse.
    private func clickTrack(
        bpm: Double,
        seconds: Double = 30,
        offset: Double = 0.35
    ) -> [Float] {
        let count = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: count)
        let period = 60.0 / bpm
        var beat = offset
        var beatIndex = 0
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let value = Float((seed >> 33) & 0xFFFF) / Float(0xFFFF)
            return value * 2 - 1
        }
        while beat < seconds - 0.1 {
            let start = Int(beat * sampleRate)
            let length = Int(0.045 * sampleRate)
            let accent: Float = beatIndex % 4 == 0 ? 1.0 : 0.55
            for i in 0..<length where start + i < count {
                let envelope = Float(exp(-Double(i) / Double(length) * 5.0))
                samples[start + i] += noise() * envelope * accent
            }
            beat += period
            beatIndex += 1
        }
        return samples
    }

    func testDetectsTemposAcrossTheRange() {
        // 87–128 BPM: the half-time grid falls below the 65 BPM scan limit.
        let bpms: [Double] = [87, 100, 116, 123.48, 128]
        for bpm in bpms {
            let samples = clickTrack(bpm: bpm)
            guard let analysis = Automix.analyzeSamples(mono: samples, sampleRate: sampleRate) else {
                XCTFail("No analysis for \(bpm) BPM")
                continue
            }
            XCTAssertEqual(analysis.version, 2)
            XCTAssertEqual(analysis.bpm, bpm, accuracy: 0.6, "bpm \(analysis.bpm) vs \(bpm)")
            XCTAssertEqual(analysis.beatPeriod, 60 / analysis.bpm, accuracy: 1e-9)
            // First beat is the first strong onset snapped to the grid.
            XCTAssertEqual(analysis.firstBeat, 0.35, accuracy: 0.08, "firstBeat \(analysis.firstBeat) at \(bpm)")
            XCTAssertGreaterThan(analysis.confidence, 0.18)
            XCTAssertEqual(analysis.duration, 30, accuracy: 0.01)
        }
    }

    func testRejectsShortAndSilentInput() {
        XCTAssertNil(Automix.analyzeSamples(mono: [], sampleRate: sampleRate))
        XCTAssertNil(Automix.analyzeSamples(mono: [Float](repeating: 0, count: 4000), sampleRate: sampleRate))
        XCTAssertNil(Automix.analyzeSamples(mono: [Float](repeating: 0, count: 44_100), sampleRate: sampleRate))
        XCTAssertNil(Automix.analyzeSamples(
            mono: [Float](repeating: 0.1, count: 44_100),
            sampleRate: sampleRate
        ))
    }

    func testNormalizeBPM() {
        XCTAssertEqual(Automix.normalizeBPM(70), 140, accuracy: 1e-9)
        XCTAssertEqual(Automix.normalizeBPM(120), 120, accuracy: 1e-9)
        XCTAssertEqual(Automix.normalizeBPM(180), 90, accuracy: 1e-9)
        XCTAssertEqual(Automix.normalizeBPM(240), 120, accuracy: 1e-9)
        XCTAssertEqual(Automix.normalizeBPM(90), 90, accuracy: 1e-9)
    }

    private func analysis(
        bpm: Double,
        firstBeat: Double = 0.2,
        offset: Double = 0.2,
        duration: Double = 200
    ) -> Automix.Analysis {
        Automix.Analysis(
            bpm: bpm,
            beatPeriod: 60 / bpm,
            firstBeat: firstBeat,
            offset: offset,
            duration: duration,
            confidence: 1.0
        )
    }

    func testPlanBlendHappyPath() {
        let a = analysis(bpm: 120)
        let b = analysis(bpm: 120)
        let plan = Automix.planBlend(a: a, b: b, duration: 200, currentTime: 0)
        XCTAssertNotNil(plan)
        guard let plan else { return }
        XCTAssertEqual(plan.blendBars, 4)
        XCTAssertEqual(plan.blendBeats, 16)
        XCTAssertEqual(plan.blendSeconds, 8, accuracy: 1e-9)
        XCTAssertEqual(plan.mixStart, 190.2, accuracy: 1e-9)
        XCTAssertEqual(plan.mixEnd, 198.2, accuracy: 1e-9)
        XCTAssertEqual(plan.inStart, 0.2, accuracy: 1e-9)
        XCTAssertEqual(plan.rateB, 1.0, accuracy: 1e-9)
        XCTAssertEqual(plan.tempoA, 120, accuracy: 1e-9)
        XCTAssertEqual(plan.tempoB, 120, accuracy: 1e-9)
        XCTAssertTrue(plan.rateMatched)
    }

    func testPlanBlendShortTrackUsesTwoBars() {
        let a = analysis(bpm: 120, duration: 50)
        let b = analysis(bpm: 120, duration: 200)
        let plan = Automix.planBlend(a: a, b: b, duration: 50, currentTime: 0)
        XCTAssertEqual(plan?.blendBars, 2)
        XCTAssertEqual(plan?.blendBeats, 8)
        XCTAssertEqual(plan?.blendSeconds ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(plan?.mixStart ?? 0, 44.2, accuracy: 1e-9)
        XCTAssertEqual(plan?.mixEnd ?? 0, 48.2, accuracy: 1e-9)
    }

    func testPlanBlendTempoMatchAndClamp() {
        // 120 vs 100 BPM -> normalised rate 1.2, clamped to 1.08.
        let a = analysis(bpm: 120)
        let b = analysis(bpm: 100)
        let plan = Automix.planBlend(a: a, b: b, duration: 200, currentTime: 0)
        XCTAssertEqual(plan?.tempoA ?? 0, 120, accuracy: 1e-9)
        XCTAssertEqual(plan?.tempoB ?? 0, 100, accuracy: 1e-9)
        XCTAssertEqual(plan?.rateB ?? 0, 1.08, accuracy: 1e-9)
        XCTAssertEqual(plan?.rateMatched, false)

        // 90 vs 100 BPM -> 0.9, clamped to 0.92.
        let c = analysis(bpm: 90)
        let d = analysis(bpm: 100)
        let low = Automix.planBlend(a: c, b: d, duration: 200, currentTime: 0)
        XCTAssertEqual(low?.rateB ?? 0, 0.92, accuracy: 1e-9)
    }

    func testPlanBlendIncomingStartFallback() {
        // Incoming first grid beat is too late for the blend, but the track is
        // long enough to start from zero instead.
        let a = analysis(bpm: 120)
        let b = analysis(bpm: 120, firstBeat: 5, offset: 5, duration: 12)
        let plan = Automix.planBlend(a: a, b: b, duration: 200, currentTime: 0)
        XCTAssertEqual(plan?.inStart, 0)
    }

    func testPlanBlendReturnsNilCases() {
        let a = analysis(bpm: 120)
        let b = analysis(bpm: 120)

        XCTAssertNil(Automix.planBlend(a: nil, b: b, duration: 200, currentTime: 0))
        XCTAssertNil(Automix.planBlend(a: a, b: nil, duration: 200, currentTime: 0))
        var zeroBPM = a
        zeroBPM.bpm = 0
        XCTAssertNil(Automix.planBlend(a: zeroBPM, b: b, duration: 200, currentTime: 0))
        var zeroPeriod = b
        zeroPeriod.beatPeriod = 0
        XCTAssertNil(Automix.planBlend(a: a, b: zeroPeriod, duration: 200, currentTime: 0))
        var zeroDuration = a
        zeroDuration.duration = 0
        XCTAssertNil(Automix.planBlend(a: zeroDuration, b: b, duration: 0, currentTime: 0))

        // Short tracks under 24 s have no beat blend.
        XCTAssertNil(Automix.planBlend(a: a, b: b, duration: 20, currentTime: 0))
        // Too late to arm: mixStart is 190.2 and current time is 190.1.
        XCTAssertNil(Automix.planBlend(a: a, b: b, duration: 200, currentTime: 190.1))
        // Incoming track shorter than the blend at the matched rate.
        let short = analysis(bpm: 120, firstBeat: 0.2, offset: 0.2, duration: 5)
        XCTAssertNil(Automix.planBlend(a: a, b: short, duration: 200, currentTime: 0))
    }

    func testGainCurvesMatchFormulas() {
        let curves = Automix.gainCurves(count: 5)
        XCTAssertEqual(curves.aHigh[0], 1, accuracy: 1e-9)
        XCTAssertEqual(curves.aHigh[4], 0, accuracy: 1e-9)
        XCTAssertEqual(curves.aLow[0], 1, accuracy: 1e-9)
        XCTAssertEqual(curves.aLow[4], 0, accuracy: 1e-9)
        XCTAssertEqual(curves.bHigh[0], 0, accuracy: 1e-9)
        XCTAssertEqual(curves.bHigh[4], 1, accuracy: 1e-9)
        XCTAssertEqual(curves.bLow[0], 0, accuracy: 1e-9)
        XCTAssertEqual(curves.bLow[4], 1, accuracy: 1e-9)

        let x = 0.75
        let half = (x - 0.5) * Double.pi
        XCTAssertEqual(curves.aHigh[3], pow(cos(x * .pi / 2), 4), accuracy: 1e-9)
        XCTAssertEqual(curves.aLow[3], cos(half), accuracy: 1e-9)
        XCTAssertEqual(curves.bHigh[3], sin(x * .pi / 2), accuracy: 1e-9)
        XCTAssertEqual(curves.bLow[3], sin(half), accuracy: 1e-9)
        XCTAssertEqual(curves.aLow[2], 1, accuracy: 1e-9)
        XCTAssertEqual(curves.bLow[2], 0, accuracy: 1e-9)

        let full = Automix.gainCurves()
        XCTAssertEqual(full.aHigh.count, 96)
        XCTAssertEqual(Automix.sampleCurve(full.bHigh, at: 0.5), 1 / sqrt(2), accuracy: 1e-4)
    }

    func testAutomixBiquadResponses() {
        var low = AutomixBiquad()
        low.setLowpass(fc: 250, q: 0.707, sr: 48_000)
        XCTAssertEqual(low.magnitude(at: 250, sampleRate: 48_000), 1 / sqrt(2), accuracy: 0.02)
        XCTAssertEqual(low.magnitude(at: 20, sampleRate: 48_000), 1, accuracy: 0.02)
        XCTAssertLessThan(low.magnitude(at: 8_000, sampleRate: 48_000), 0.01)

        var high = AutomixBiquad()
        high.setHighpass(fc: 250, q: 0.707, sr: 48_000)
        XCTAssertEqual(high.magnitude(at: 250, sampleRate: 48_000), 1 / sqrt(2), accuracy: 0.02)
        XCTAssertEqual(high.magnitude(at: 10_000, sampleRate: 48_000), 1, accuracy: 0.05)
        XCTAssertLessThan(high.magnitude(at: 20, sampleRate: 48_000), 0.02)

        var sweep = AutomixBiquad()
        sweep.setLowpass(fc: 320, q: 0.6, sr: 48_000)
        // A biquad's magnitude at its cutoff equals Q (0.6 for the sweep).
        XCTAssertEqual(sweep.magnitude(at: 320, sampleRate: 48_000), 0.6, accuracy: 0.02)
        sweep.setLowpass(fc: 20_000, q: 0.6, sr: 48_000)
        XCTAssertEqual(sweep.magnitude(at: 400, sampleRate: 48_000), 1, accuracy: 0.02)

        // A sine through the low-pass keeps its passband level.
        var filter = AutomixBiquad()
        filter.setLowpass(fc: 250, q: 0.707, sr: 48_000)
        var peak = 0.0
        for i in 0..<4_800 {
            let x = sin(2 * Double.pi * 100 * Double(i) / 48_000)
            let y = filter.process(x)
            if i > 800 { peak = max(peak, abs(y)) }
        }
        XCTAssertEqual(peak, 1, accuracy: 0.03)
    }

    func testSweepFrequency() {
        XCTAssertEqual(Automix.sweepFrequency(elapsed: 0, curveStart: 0, blendSeconds: 8), 20_000)
        XCTAssertEqual(Automix.sweepFrequency(elapsed: 2.8, curveStart: 0, blendSeconds: 8), 20_000)
        XCTAssertEqual(
            Automix.sweepFrequency(elapsed: 8 * 0.98, curveStart: 0, blendSeconds: 8),
            320,
            accuracy: 0.01
        )
        let mid = Automix.sweepFrequency(elapsed: (2.8 + 7.84) / 2, curveStart: 0, blendSeconds: 8)
        XCTAssertEqual(mid, sqrt(20_000 * 320), accuracy: 5)
    }

    func testLoudnessGain() {
        XCTAssertEqual(Automix.targetGain(forDB: nil), 1)
        XCTAssertEqual(Automix.targetGain(forDB: -15), 1, accuracy: 1e-9)
        // Very quiet track wants more than max gain: clamped at 1.4.
        XCTAssertEqual(Automix.targetGain(forDB: -30), 1.4, accuracy: 1e-9)
        // Very loud track wants less than min gain: clamped at 0.55.
        XCTAssertEqual(Automix.targetGain(forDB: -5), 0.55, accuracy: 1e-9)
        // -10 dB -> -5 dB correction -> 10^(-5/20).
        XCTAssertEqual(Automix.targetGain(forDB: -10), pow(10, -5.0 / 20), accuracy: 1e-9)

        XCTAssertEqual(Automix.loudnessDB(sumOfSquares: 6, sampleCount: 6) ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(
            Automix.roundedLoudness(-12.345),
            -12.3,
            accuracy: 0.0001
        )
    }

    func testAnalysisKeyRoundsDuration() {
        XCTAssertEqual(Automix.analysisKey(trackID: "abc", duration: 200.4), "abc|200")
        XCTAssertEqual(Automix.analysisKey(trackID: "abc", duration: 200.6), "abc|201")
        XCTAssertEqual(Automix.curvePoints, 96)
    }
}
