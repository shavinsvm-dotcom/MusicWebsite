import XCTest
import LyricSettleCore

final class LyricSettleTests: XCTestCase {
    /// Every row distance must leave its old place and come back to rest. A
    /// row that never moves, or a curve that never settles, fails here.
    func testEveryRowDistanceLeavesRestAndComesHome() {
        let gaps: [Double] = [0.6, 1.5, 3.0]
        let drop: Double = 60

        for gap in gaps {
            var previousDelay = -1.0
            for distance in 0...LyricSettle.maxSteps {
                let spring = LyricSettle.spring(distance: distance, gap: gap)
                let settled = LyricSettle.settleTime(spring: spring)
                let start = LyricSettle.restingOffset(drop: drop, elapsed: 0, spring: spring)
                let moved = LyricSettle.restingOffset(drop: drop, elapsed: spring.delay + 0.05, spring: spring)
                let peakTime = spring.delay
                    + (spring.response / 2)
                    / (1 - spring.dampingFraction * spring.dampingFraction).squareRoot()
                let peak = LyricSettle.restingOffset(drop: drop, elapsed: peakTime, spring: spring)
                let end = LyricSettle.restingOffset(drop: drop, elapsed: settled, spring: spring)

                XCTAssertEqual(start, drop, accuracy: 0.0001,
                               "row \(distance) must start at its old place")
                XCTAssertGreaterThan(abs(moved - start), drop * 0.01,
                                     "row \(distance) at gap \(gap) must start moving")
                XCTAssertLessThan(peak, 0,
                                  "row \(distance) at gap \(gap) must overshoot its new place")
                XCTAssertLessThan(abs(end), 0.5,
                                  "row \(distance) at gap \(gap) must come back to rest")
                XCTAssertGreaterThanOrEqual(spring.delay, previousDelay,
                                            "outer rows must not start before inner rows")
                previousDelay = spring.delay

                print(String(
                    format: "distance %d gap %.2f: start %.2f, moved@%.3fs %.2f, overshoot %.2f, end %.4f (settled %.3fs)",
                    distance, gap, start, spring.delay + 0.05, moved, peak, end, settled
                ))
            }
        }
    }

    /// A row must be at rest before its delay and still at rest after the
    /// settle window. This catches a delay that never releases or a tail that
    /// never finishes.
    func testRowsWaitForTheirOwnDelayAndThenRest() {
        for gap in [0.6, 1.5, 3.0] {
            for distance in 0...LyricSettle.maxSteps {
                let spring = LyricSettle.spring(distance: distance, gap: gap)
                if spring.delay > 0 {
                    let before = LyricSettle.restingOffset(drop: 30, elapsed: spring.delay - 0.001, spring: spring)
                    XCTAssertEqual(before, 30, accuracy: 0.0001,
                                   "row \(distance) must not move before its delay")
                }
                let after = LyricSettle.restingOffset(
                    drop: 30,
                    elapsed: LyricSettle.settleTime(spring: spring) + 0.5,
                    spring: spring
                )
                XCTAssertEqual(after, 0, accuracy: 0.5,
                               "row \(distance) must stay at rest after the settle")
            }
        }
    }

    /// The gap spring must push rows away from the sung line on each side,
    /// with no movement on the line itself and a cap on far rows.
    func testGapSpringOpensBothSidesOfTheLine() {
        XCTAssertEqual(LyricSettle.spreadSteps(index: 5, anchor: 5), 0)
        XCTAssertEqual(LyricSettle.spreadSteps(index: 6, anchor: 5), 1)
        XCTAssertEqual(LyricSettle.spreadSteps(index: 8, anchor: 5), 3)
        XCTAssertEqual(LyricSettle.spreadSteps(index: 20, anchor: 5), 3)
        XCTAssertEqual(LyricSettle.spreadSteps(index: 4, anchor: 5), -1)
        XCTAssertEqual(LyricSettle.spreadSteps(index: 0, anchor: 5), -3)
        XCTAssertEqual(LyricSettle.spreadSteps(index: -1, anchor: 0), -1)
        let near = Double(LyricSettle.spreadSteps(index: 6, anchor: 5)) * LyricSettle.spreadPoints
        let far = Double(LyricSettle.spreadSteps(index: 8, anchor: 5)) * LyricSettle.spreadPoints
        XCTAssertEqual(near, LyricSettle.spreadPoints)
        XCTAssertEqual(far, 3 * LyricSettle.spreadPoints)
        print("gap steps: above \(LyricSettle.spreadSteps(index: 0, anchor: 5)), line 0, below \(LyricSettle.spreadSteps(index: 8, anchor: 5)); gap points near \(near), far \(far)")
    }

    /// The gap spring must start closed, move on its own spring and come to
    /// rest fully open. The reverse is the close that armSpread runs.
    func testGapSpringStartsAndSettles() {
        let spring = LyricSettle.gapSpring
        let start = LyricSettle.progress(elapsed: 0, spring: spring)
        let moving = LyricSettle.progress(elapsed: 0.1, spring: spring)
        let end = LyricSettle.progress(
            elapsed: LyricSettle.settleTime(spring: spring),
            spring: spring
        )
        XCTAssertEqual(start, 0, accuracy: 0.0001, "the gaps must start closed")
        XCTAssertGreaterThan(moving, 0.01, "the gaps must start opening")
        XCTAssertEqual(end, 1, accuracy: 0.001, "the gaps must finish fully open")
        XCTAssertEqual(LyricSettle.gapCloseDelay(glideDuration: 0.78), 0.702, accuracy: 0.0001)
        XCTAssertEqual(LyricSettle.gapCloseDelay(glideDuration: 0.22), 0.42, accuracy: 0.0001)
        print(String(format: "gap spring: start %.3f, moved@0.1s %.3f, open %.4f, close at %.3fs", start, moving, end, LyricSettle.gapCloseDelay(glideDuration: 0.78)))
    }

    /// The plain lyric lift uses the same springs. Each row must start lifted,
    /// move, overshoot a little and finish at zero.
    func testPlainLyricRowsUseTheSameSettle() {
        for index in 0..<8 {
            let spring = LyricSettle.spring(distance: index, gap: 2.5)
            let steps = LyricSettle.spreadSteps(index: index, anchor: 0)
            let lift = LyricSettle.plainLift
                + LyricSettle.plainSpreadPoints * Double(steps)
            let start = LyricSettle.restingOffset(drop: lift, elapsed: 0, spring: spring)
            let end = LyricSettle.restingOffset(
                drop: lift,
                elapsed: LyricSettle.settleTime(spring: spring),
                spring: spring
            )
            XCTAssertEqual(start, lift, accuracy: 0.0001,
                           "plain row \(index) must start lifted")
            XCTAssertLessThan(abs(end), 0.5,
                              "plain row \(index) must land at rest")
        }
    }

    /// The active line must pop past its resting scale and come home. An
    /// overdamped or missing curve would leave the line static or slow.
    func testActiveLinePopsPastRestAndComesHome() {
        let spring = LyricSettle.activeSpring
        XCTAssertGreaterThan(spring.dampingFraction, 0)
        XCTAssertLessThan(spring.dampingFraction, 1, "the active pop needs an overshoot")
        XCTAssertEqual(LyricSettle.progress(elapsed: 0, spring: spring), 0, accuracy: 0.0001)

        let settled = LyricSettle.settleTime(spring: spring)
        var peak = 0.0
        var peakAt = 0.0
        var elapsed = 0.0
        while elapsed <= settled {
            let value = LyricSettle.progress(elapsed: elapsed, spring: spring)
            if value > peak {
                peak = value
                peakAt = elapsed
            }
            elapsed += 0.005
        }

        let rest = LyricSettle.progress(elapsed: settled, spring: spring)
        XCTAssertGreaterThan(peak, 1.04, "the active line must overshoot its final scale")
        XCTAssertEqual(rest, 1, accuracy: 0.002, "the active line must come home")
        print(String(
            format: "active pop: boost %.2f%%, overshoot %.2f%% at %.3fs, rest %.4f at %.3fs",
            LyricSettle.activeScaleBoost * 100,
            (peak - 1) * 100,
            peakAt,
            rest,
            settled
        ))
    }

    /// The lyric sheet must wake at line starts, not thirty times a second.
    /// This walks a three-minute song both ways and counts clock reads.
    func testLineClockWakesAtLineStartsInsteadOfPolling() {
        let timestamps = stride(from: 0.0, to: 180.0, by: 4.0).map { $0 }
        let before = Int(180.0 * 30.0)

        var time = 0.3
        var wakes = 0
        while true {
            let step = LyricLineClock.step(timestamps: timestamps, time: time, isPlaying: true)
            wakes += 1
            guard let wait = step.wait else { break }
            time += wait
        }

        XCTAssertEqual(wakes, timestamps.count,
                       "one clock read for the starting line and one for each later line")
        XCTAssertLessThan(wakes, before / 100,
                          "line scheduling must remove almost all clock reads")
        print("line clock: \(wakes) clock reads over 180s instead of \(before) at 30 Hz")
    }

    /// Before the first line, on a line, in a gap and after the last line.
    /// A paused singer wakes for nothing.
    func testLineClockFindsTheActiveLineAndRestsWhenPaused() {
        let timestamps = [1.0, 3.0, 8.0]

        XCTAssertNil(LyricLineClock.lineIndex(timestamps: timestamps, time: 0.5))
        XCTAssertEqual(LyricLineClock.lineIndex(timestamps: timestamps, time: 1.0), 0)
        XCTAssertEqual(LyricLineClock.lineIndex(timestamps: timestamps, time: 7.9), 1)
        XCTAssertEqual(LyricLineClock.lineIndex(timestamps: timestamps, time: 8.0), 2)
        XCTAssertEqual(LyricLineClock.lineIndex(timestamps: timestamps, time: 99), 2)
        XCTAssertNil(LyricLineClock.lineIndex(timestamps: [], time: 2))

        let before = LyricLineClock.step(timestamps: timestamps, time: 0.5, isPlaying: true)
        XCTAssertNil(before.line)
        XCTAssertEqual(before.wait ?? 0, 0.5, accuracy: 0.0001)

        let onLine = LyricLineClock.step(timestamps: timestamps, time: 3.0, isPlaying: true)
        XCTAssertEqual(onLine.line, 1)
        XCTAssertEqual(onLine.wait ?? 0, 5.0, accuracy: 0.0001)

        let paused = LyricLineClock.step(timestamps: timestamps, time: 2.0, isPlaying: false)
        XCTAssertEqual(paused.line, 0)
        XCTAssertNil(paused.wait, "a paused line must not schedule clock reads")

        let afterLast = LyricLineClock.step(timestamps: timestamps, time: 9.0, isPlaying: true)
        XCTAssertEqual(afterLast.line, 2)
        XCTAssertNil(afterLast.wait, "the last line has nothing left to wake for")

        let early = LyricLineClock.step(timestamps: [1.0], time: 0.9999, isPlaying: true)
        XCTAssertEqual(early.wait ?? 0, 0.01, accuracy: 0.0001,
                       "a clock that wakes early must not spin")
    }

    /// A karaoke line must not hand a fresh clock value to every word on every
    /// tick. This walks ten .45 s words at 30 Hz and counts how many words change
    /// phase per frame. The old all-words path changed all ten on every frame.
    func testKaraokeOnlyLiveWordsChangeEachTick() {
        let wordCount = 10
        let wordLength = 0.45
        let end = wordLength * Double(wordCount)

        var previous: [KaraokePhase]?
        var changedTotal = 0
        var maxChanged = 0
        var frames = 0
        var time = 0.0
        while time <= end + KaraokeTiming.glowTail + 0.05 {
            var current: [KaraokePhase] = []
            current.reserveCapacity(wordCount)
            for index in 0..<wordCount {
                let start = wordLength * Double(index)
                current.append(
                    KaraokeTiming.phase(start: start, end: start + wordLength, time: time)
                )
            }
            if let previous {
                let changed = zip(previous, current).filter { $0 != $1 }.count
                changedTotal += changed
                maxChanged = max(maxChanged, changed)
            }
            previous = current
            frames += 1
            time += 1.0 / 30.0
        }

        let allWordsPath = frames * wordCount
        XCTAssertLessThanOrEqual(maxChanged, 3,
                                 "only the live words and their tails may change on one tick")
        XCTAssertLessThan(changedTotal, allWordsPath / 4,
                          "static words must not redraw on every frame")
        XCTAssertEqual(KaraokeTiming.phase(start: 1.0, end: 2.0, time: 0.5), .upcoming)
        XCTAssertEqual(KaraokeTiming.phase(start: 1.0, end: 2.0, time: 1.5), .live(1.5))
        XCTAssertEqual(KaraokeTiming.phase(start: 1.0, end: 2.0, time: 2.3), .finished)
        print("karaoke phases: \(changedTotal) word changes over \(frames) frames (max \(maxChanged) per frame); all-words path would be \(allWordsPath)")
    }
}
