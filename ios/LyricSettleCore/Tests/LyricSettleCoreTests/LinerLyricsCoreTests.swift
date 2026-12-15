import XCTest
@testable import LyricSettleCore

final class LinerLyricsCoreTests: XCTestCase {
    func testBuilderSplitsWordSyncedTokensAndKeepsSpaces() {
        let inputs = [
            LinerLineInput(
                text: "Neon on the windshield",
                startMs: 0,
                endMs: 24_000,
                words: [
                    LinerWordInput(text: "Neon ", startMs: 0, endMs: 3_500),
                    LinerWordInput(text: "on ", startMs: 3_500, endMs: 6_500),
                    LinerWordInput(text: "the ", startMs: 6_500, endMs: 9_000),
                    LinerWordInput(text: "windshield", startMs: 9_000, endMs: 24_000)
                ]
            )
        ]
        let model = LinerLyricsBuilder.build(inputs)
        XCTAssertEqual(model.shiftMs, LinerLyricsBuilder.richSyncShiftMs)
        XCTAssertTrue(model.timed)
        let line = model.lines[0]
        XCTAssertEqual(line.endMs, 24_000)
        XCTAssertTrue(line.nextStartMs.isInfinite)
        let visible = line.tokens.filter { !$0.space }
        XCTAssertEqual(visible.map(\.text), ["Neon", "on", "the", "windshield"])
        XCTAssertEqual(visible.map(\.startMs), [0, 3_500, 6_500, 9_000])
        XCTAssertEqual(visible.map(\.durationMs), [3_500, 3_000, 2_500, 15_000])
        XCTAssertTrue(line.tokens.contains { $0.space && $0.text == " " })
    }

    func testLineSyncedFallbackUsesFiftyMsWordStepsAndZeroDuration() {
        let inputs = [
            LinerLineInput(text: "Neon on the windshield", startMs: 1_000, endMs: 5_000)
        ]
        let model = LinerLyricsBuilder.build(inputs)
        XCTAssertEqual(model.shiftMs, LinerLyricsBuilder.lineSyncShiftMs)
        let words = model.lines[0].tokens.filter { !$0.space }
        XCTAssertEqual(words.map(\.startMs), [1_000, 1_050, 1_100, 1_150])
        XCTAssertTrue(words.allSatisfy { $0.durationMs == 0 })
    }

    func testTokenSweepLeadWidthAndGlowMatchLiner() {
        let line = LinerLyricLine(
            startMs: 0,
            durationMs: 24_000,
            endMs: 24_000,
            nextStartMs: 24_000,
            tokens: [
                LinerLyricToken(text: "short", startMs: 0, durationMs: 1_000),
                LinerLyricToken(text: "windshield", startMs: 9_000, durationMs: 15_000)
            ]
        )
        let tracker = LinerExitTracker()
        let short = tracker.tokenHighlight(
            token: line.tokens[0], lineIndex: 0, line: line,
            timeMs: 500, now: 500
        )
        XCTAssertEqual(short?.solid ?? -9, 0.4, accuracy: 0.0001)
        XCTAssertEqual(short?.clear ?? -9, 0.5, accuracy: 0.0001)
        XCTAssertEqual(short?.glowRem, 0)

        let long = tracker.tokenHighlight(
            token: line.tokens[1], lineIndex: 0, line: line,
            timeMs: 9_000, now: 9_000
        )
        XCTAssertEqual(long?.solid ?? -9, -0.1, accuracy: 0.0001)
        XCTAssertEqual(long?.glowRem ?? 9, 0.8, accuracy: 0.0001)

        let settled = tracker.tokenHighlight(
            token: line.tokens[1], lineIndex: 0, line: line,
            timeMs: 24_040, now: 24_040
        )
        XCTAssertEqual(settled?.solid ?? -9, 0.902666, accuracy: 0.001)
        XCTAssertGreaterThan(settled?.glowRem ?? -1, 0)
        XCTAssertLessThan(settled?.glowRem ?? 9, 0.05)

        let afterExit = tracker.tokenHighlight(
            token: line.tokens[1], lineIndex: 0, line: line,
            timeMs: 24_300, now: 24_300
        )
        XCTAssertLessThan(afterExit?.opacity ?? 1, 1)
        XCTAssertGreaterThan(afterExit?.opacity ?? 0, 0)
        XCTAssertEqual(afterExit?.glowRem, 0)
    }

    func testLineExitAndAnimationWindow() {
        let line = LinerLyricLine(
            startMs: 0, durationMs: 4_000, endMs: 4_000, nextStartMs: 4_000,
            tokens: [LinerLyricToken(text: "hello", startMs: 0, durationMs: 4_000)]
        )
        let tracker = LinerExitTracker()
        XCTAssertEqual(LinerExitTracker.exitMs(for: line), 4_050)
        XCTAssertTrue(tracker.isLineAnimating(lineIndex: 0, line: line, timeMs: 500, now: 500))
        XCTAssertFalse(tracker.isLineAnimating(lineIndex: 0, line: line, timeMs: 8_000, now: 8_000))
        XCTAssertTrue(tracker.isExiting(lineIndex: 0, line: line, timeMs: 4_200, now: 4_200))
        XCTAssertFalse(tracker.isExiting(lineIndex: 0, line: line, timeMs: 4_700, now: 4_700))
    }

    func testScrollPlanPlacesActiveLineAtTargetRatio() {
        let lines = (0..<5).map { index in
            LinerLyricLine(
                startMs: Double(index) * 4_000,
                durationMs: 4_000,
                endMs: Double(index) * 4_000 + 4_000,
                nextStartMs: Double(index + 1) * 4_000
            )
        }
        let boxes = lines.enumerated().map { index, line in
            LinerLineBox(top: Double(index) * 80, height: 80, line: line)
        }
        let target = LinerScrollPlan.scrollTarget(
            boxes: boxes,
            scrollTime: 4_200 + LinerScrollPlan.timeOffsetMs,
            viewportHeight: 600
        )
        XCTAssertEqual(target.anchor, 1)
        let centre = boxes[1].top + boxes[1].height / 2
        XCTAssertEqual(target.scrollTop, centre - 600 * 0.5, accuracy: 0.001)
        XCTAssertFalse(target.overflows)
        XCTAssertGreaterThan(LinerScrollPlan.maxScroll(boxes: boxes, viewportHeight: 600), 0)
    }

    func testScrollFollowerOnlyMovesWhenALineEntersOrTimeJumps() {
        let lines = (0..<4).map { index in
            LinerLyricLine(
                startMs: Double(index) * 3_000,
                durationMs: 3_000,
                endMs: Double(index) * 3_000 + 3_000,
                nextStartMs: Double(index + 1) * 3_000
            )
        }
        let boxes = lines.enumerated().map { index, line in
            LinerLineBox(top: Double(index) * 90, height: 90, line: line)
        }
        let follower = LinerScrollFollower()
        let first = follower.decide(boxes: boxes, timeMs: 0, viewportHeight: 500)
        XCTAssertNotNil(first)
        XCTAssertNil(follower.decide(boxes: boxes, timeMs: 100, viewportHeight: 500))
        let next = follower.decide(boxes: boxes, timeMs: 3_100, viewportHeight: 500)
        XCTAssertNotNil(next)
        XCTAssertEqual(next?.anchor, 1)
        let jumped = follower.decide(boxes: boxes, timeMs: 9_200, viewportHeight: 500)
        XCTAssertNotNil(jumped)
        XCTAssertEqual(jumped?.anchor, 3)
    }

    func testScrollMotionStaggersLinesByDirection() {
        let motion = LinerScrollMotion()
        motion.setMax(2_000)
        motion.glideTo(400, anchor: 2, now: 1_000)
        XCTAssertEqual(motion.position, 400)
        let above = LinerScrollMotion.glideDuration(relativeIndex: -1, delta: 400)
        let below = LinerScrollMotion.glideDuration(relativeIndex: 1, delta: 400)
        XCTAssertEqual(above, 770, accuracy: 0.001)
        XCTAssertGreaterThan(below, above)

        // At the start of the glide every line is still at its old place:
        // position jumped by 400 and the offset gives 400 back.
        XCTAssertEqual(motion.offsetFor(index: 2, now: 1_000), 400, accuracy: 0.001)
        motion.step(now: 1_000 + 2_000, elapsedMs: 16)
        XCTAssertFalse(motion.isMoving())
        XCTAssertEqual(motion.offsetFor(index: 1, now: 3_100), 0, accuracy: 0.001)
    }

    func testEdgeFogStartsOnAtTheBottomAndFadesWhenEdgesAreReached() {
        let fog = LinerEdgeFog()
        XCTAssertEqual(fog.insets(height: 800, now: 1_000).top, 0)
        XCTAssertEqual(fog.insets(height: 800, now: 1_000).bottom, 800 * 0.26, accuracy: 0.001)
        XCTAssertTrue(fog.track(atTop: false, atBottom: false, now: 1_000))
        XCTAssertFalse(fog.track(atTop: false, atBottom: false, now: 1_100))
        XCTAssertTrue(fog.isMoving(now: 1_100))
        let movingTop = fog.insets(height: 800, now: 1_100).top
        XCTAssertGreaterThan(movingTop, 0)
        XCTAssertLessThan(movingTop, 800 * 0.22)
        XCTAssertTrue(fog.track(atTop: true, atBottom: true, now: 1_200))
        XCTAssertEqual(fog.insets(height: 800, now: 2_000).top, 0, accuracy: 0.001)
        XCTAssertEqual(fog.insets(height: 800, now: 2_000).bottom, 0, accuracy: 0.001)
        XCTAssertFalse(fog.isMoving(now: 2_000))
    }

    func testTextLayoutWrapsWholeWordsAndAligns() {
        let tokens = LinerLyricsBuilder.lineSyncedTokens(
            text: "one two three four",
            startMs: 0
        )
        let width: (String) -> Double = { text in
            if text == " " { return 4 }
            return Double(text.count) * 10
        }
        let runs = LinerTextLayout.blockRuns(tokens: tokens, measure: width)
        let placed = LinerTextLayout.wrap(runs: runs, maxWidth: 100)
        let extents = LinerTextLayout.rowExtents(runs: runs, placed: placed)
        // "one two" = 30 + 4 + 30 = 64; adding "three" (54) exceeds 100.
        XCTAssertGreaterThan(extents.count, 1)
        XCTAssertLessThanOrEqual(extents[0], 100)
        XCTAssertEqual(LinerTextLayout.alignOffset(align: .start, rowWidth: 60, maxWidth: 100), 0)
        XCTAssertEqual(LinerTextLayout.alignOffset(align: .end, rowWidth: 60, maxWidth: 100), 40)
        XCTAssertEqual(LinerTextLayout.alignOffset(align: .center, rowWidth: 60, maxWidth: 100), 20)
        XCTAssertEqual(LinerTextLayout.alignOffset(align: .end, rowWidth: 140, maxWidth: 100), -20)
    }

    func testOldLyricsTypographyMatchesPreviousView() {
        // Values copied from LyricsView.swift and KaraokeLyrics.swift at
        // 3e9c170, the last commit before the canvas port.
        let spec = OldLyricsTypography.shared
        XCTAssertEqual(spec.fontDesign, "serif")
        XCTAssertEqual(spec.fontWeight, "semibold")
        XCTAssertEqual(spec.fontSize, 29)
        XCTAssertEqual(spec.tracking, -0.35)
        XCTAssertEqual(spec.lineSpacing, 6)
        XCTAssertEqual(spec.rowPaddingY, 10)
        XCTAssertEqual(spec.pageMargin, 24)
        XCTAssertEqual(spec.capsuleWidth, 2)
        XCTAssertEqual(spec.capsuleGap, 12)
        XCTAssertEqual(spec.capsuleHeight, 25)
        XCTAssertEqual(spec.capsuleTop, 4)
        XCTAssertEqual(spec.topInset, 4)
        XCTAssertEqual(spec.inactiveOpacity, 0.38)
        XCTAssertEqual(spec.activeOpacity, 1)
        XCTAssertEqual(spec.activeScaleBoost, 0.05)
        XCTAssertEqual(spec.letterScaleBoost, 0.08)
        XCTAssertEqual(spec.wordScaleBoost, 0.05)
        XCTAssertEqual(spec.wordSpaceRatio, 0.26)
        XCTAssertEqual(spec.karaokeLead, 0.05)
        XCTAssertEqual(spec.wordSpacing, 7.54, accuracy: 0.0001)
        XCTAssertEqual(spec.frameLeft, 38)
        // Old column: screen width - 24 * 2 - 2 pt capsule - 12 pt gap.
        XCTAssertEqual(spec.textColumnWidth(containerWidth: 393), 331)
        XCTAssertEqual(spec.textColumnWidth(containerWidth: 430), 368)
    }

    func testKaraokeFillSweepsFromWordStartToEnd() {
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 1.9, start: 2, end: 4), 0)
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 2, start: 2, end: 4), 0)
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 3, start: 2, end: 4), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 3.5, start: 2, end: 4), 0.75, accuracy: 0.0001)
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 4, start: 2, end: 4), 1)
        XCTAssertEqual(LinerKaraokeFill.wordFraction(time: 9, start: 2, end: 4), 1)
        XCTAssertEqual(LinerKaraokeFill.letterFraction(time: 2.5, start: 2, end: 2.5), 1)
        XCTAssertEqual(LinerKaraokeFill.letterFraction(time: 2.25, start: 2, end: 2.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LinerKaraokeFill.sweepWidth(totalWidth: 100, fraction: 0), 0)
        XCTAssertEqual(LinerKaraokeFill.sweepWidth(totalWidth: 100, fraction: 0.25), 25)
        XCTAssertEqual(LinerKaraokeFill.sweepWidth(totalWidth: 100, fraction: 1), 100)
        XCTAssertEqual(LinerKaraokeFill.sweepWidth(totalWidth: 100, fraction: 2), 100)
        // The bright width grows steadily over the word instead of jumping.
        let widths = stride(from: 2.0, through: 4.0, by: 0.25).map {
            LinerKaraokeFill.sweepWidth(
                totalWidth: 80,
                fraction: LinerKaraokeFill.wordFraction(time: $0, start: 2, end: 4)
            )
        }
        XCTAssertEqual(widths.first, 0)
        XCTAssertEqual(widths.last, 80)
        for (a, b) in zip(widths, widths.dropFirst()) {
            XCTAssertLessThanOrEqual(a, b)
        }
    }

    func testEasingCurvesHitEndpointsAndStayInRange() {
        let scroll = LinerEasing.scroll
        XCTAssertEqual(scroll(0), 0, accuracy: 0.0001)
        XCTAssertEqual(scroll(1), 1, accuracy: 0.0001)
        XCTAssertGreaterThan(scroll(0.5), 0.3)
        XCTAssertLessThan(scroll(0.5), 0.5)
        XCTAssertGreaterThan(scroll(0.75), scroll(0.5))
        XCTAssertEqual(scroll(1.4), 1, accuracy: 0.0001)
        XCTAssertEqual(LinerEasing.fog(0.5), LinerEasing.fog(0.5), accuracy: 0.0001)
        XCTAssertEqual(LinerEasing.css(0), 0, accuracy: 0.0001)
        XCTAssertEqual(LinerEasing.css(1), 1, accuracy: 0.0001)
    }
}
