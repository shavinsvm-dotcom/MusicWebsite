import Foundation

/// One rendered frame of the desktop lyric motion engine.
struct DesktopLyricsFrame {
    var position: Double
    var offsets: [Double]
    var activeScale: Double
    var topFog: Double
    var bottomFog: Double
}

/// SwiftUI driver for the Liner/desktop lyric motion:
/// - the follower scrolls the viewport to a new `scrollTop` target,
/// - each line glides from its old place on a per-line curve (the "weight"),
/// - the active line pops on the 0.36 s / 0.58 damped spring,
/// - a manual drag moves the list directly, pauses follow for 6 s and leaves
///   a decaying fling,
/// - the edge fog fades in and out over 450 ms.
///
/// The pure formulas live in `LinerScrollPlan`, `LinerScrollFollower`,
/// `LinerScrollMotion`, `LinerEdgeFog` and `LyricSettle` in LyricSettleCore.
final class DesktopLyricsMotion {
    private let motion = LinerScrollMotion()
    private let follower = LinerScrollFollower()
    private let fog = LinerEdgeFog()

    private var lastFrameMs: Double?
    private var fling: Double = 0
    private var wasFollowing = true
    /// True once the column has been placed at the current line. Before that,
    /// the first usable frame snaps there instead of gliding in from the top
    /// while the sheet opens.
    private var hasPositioned = false

    /// Clears the scroll position and every running glide.
    func resetForNewDocument() {
        motion.jumpTo(0)
        follower.reset()
        fog.enabled = true
        fling = 0
        lastFrameMs = nil
        wasFollowing = true
        hasPositioned = false
    }

    /// Resets the follower so the next frame snaps/glides to the current line.
    func beginFollowing() {
        follower.reset()
        wasFollowing = true
        fling = 0
    }

    func resetFollower() {
        follower.reset()
    }

    /// Manual drag/fling step. `scrollDelta` is positive when scrolling down
    /// the song (content moves up).
    func manualScroll(scrollDelta: Double, nowMs: Double) {
        fling = max(-4.5, min(4.5, fling * 0.4 + scrollDelta * 0.004))
        motion.scroll(to: motion.position + scrollDelta)
    }

    func frame(
        nowMs: Double,
        timeMs: Double,
        playing: Bool,
        reduceMotion: Bool,
        following: Bool,
        boxes: [LinerLineBox],
        viewportHeight: Double,
        maxScroll: Double,
        activeIndex: Int?,
        lines: [LyricLine]
    ) -> DesktopLyricsFrame {
        motion.setMax(maxScroll)

        let deltaMs = lastFrameMs.map { max(0, min(50, nowMs - $0)) } ?? 0
        lastFrameMs = nowMs

        // Fling decay: v = v * exp(-dt / 500), stops at an edge or under 0.005.
        if abs(fling) > 0.005 && deltaMs > 0 {
            let hitEdge = motion.scrollBy(fling * deltaMs)
            fling *= exp(-deltaMs / 500)
            if hitEdge || abs(fling) < 0.005 { fling = 0 }
        }

        if following {
            if !wasFollowing {
                follower.reset()
                wasFollowing = true
            }
            if !boxes.isEmpty, viewportHeight > 0,
               let decision = follower.decide(
                   boxes: boxes,
                   timeMs: timeMs,
                   viewportHeight: viewportHeight
               ) {
                if reduceMotion || !hasPositioned {
                    motion.jumpTo(decision.scrollTop)
                    hasPositioned = true
                } else {
                    motion.glideTo(decision.scrollTop, anchor: decision.anchor, now: nowMs)
                }
            }
        } else {
            wasFollowing = false
        }

        motion.step(now: nowMs, elapsedMs: deltaMs)
        _ = fog.track(atTop: motion.atTop(), atBottom: motion.atBottom(), now: nowMs)
        let insets = fog.insets(height: viewportHeight, now: nowMs)

        // Active-line pop: 1 + 0.05 * springProgress(elapsed since line start).
        // Paused or reduce-motion keeps the active line at its settled 1.05.
        var activeScale = 1.0
        if let activeIndex, lines.indices.contains(activeIndex) {
            if reduceMotion || !playing {
                activeScale = 1 + LyricSettle.activeScaleBoost
            } else if let start = lines[activeIndex].timestamp {
                let elapsed = timeMs - start * 1000
                activeScale = 1 + LyricSettle.activeScaleBoost
                    * LyricSettle.progress(elapsed: elapsed / 1000, spring: LyricSettle.activeSpring)
            } else {
                activeScale = 1 + LyricSettle.activeScaleBoost
            }
        }

        var offsets = [Double]()
        offsets.reserveCapacity(lines.count)
        for index in lines.indices {
            offsets.append(motion.offsetFor(index: index, now: nowMs))
        }

        return DesktopLyricsFrame(
            position: motion.position,
            offsets: offsets,
            activeScale: activeScale,
            topFog: insets.top,
            bottomFog: insets.bottom
        )
    }
}
