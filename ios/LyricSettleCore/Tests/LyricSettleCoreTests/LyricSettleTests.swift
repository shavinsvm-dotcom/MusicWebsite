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
}
