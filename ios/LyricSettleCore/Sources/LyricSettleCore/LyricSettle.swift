import Foundation

/// The damped spring that every lyric row uses when the highlight advances.
/// The app builds SwiftUI springs from these values and the tests evaluate the
/// same curve, so the settle has one definition instead of a feel per screen.
public enum LyricSettle {
    public struct Spring: Equatable {
        public let response: Double
        public let dampingFraction: Double
        public let delay: Double

        public init(response: Double, dampingFraction: Double, delay: Double) {
            self.response = response
            self.dampingFraction = dampingFraction
            self.delay = delay
        }
    }

    /// The furthest line behind the scroll still gets its own spring.
    public static let maxSteps: Int = 6
    /// The slowest moving line never starts later than this, so a fast passage
    /// never leaves rows moving into the next line.
    public static let maxDelay: Double = 0.21
    public static let stepDelay: Double = 0.035
    /// How far a plain lyric line lifts in before it rests.
    public static let plainLift: Double = 12
    /// Extra points one step of the gap spring adds while the column moves.
    public static let spreadPoints: Double = 6
    /// At most this many gaps from the sung line open up.
    public static let maxSpreadSteps: Int = 3
    /// The gap has its own spring, so it can open and close without waiting
    /// for the row travel's stagger.
    public static let gapSpring = Spring(response: 0.44, dampingFraction: 0.72, delay: 0)
    /// How far plain rows start apart before their entrance settle.
    public static let plainSpreadPoints: Double = 2
    /// How much the active line grows. This is a drawing transform, so it
    /// never changes the row's layout size or the spacing of the column.
    public static let activeScaleBoost: Double = 0.05
    /// A light, underdamped spring for the active-line pop. It overshoots a
    /// little before it rests.
    public static let activeSpring = Spring(response: 0.36, dampingFraction: 0.58, delay: 0)

    /// When the gaps begin to close. Hold them through most of the scroll so
    /// the extra space is seen, then let the gap spring bring them home.
    public static func gapCloseDelay(glideDuration: Double) -> Double {
        max(0.42, glideDuration * 0.9)
    }

    /// Signed steps from the sung line. Rows above move up and rows below
    /// move down, so every gap on each side opens with weight and springs
    /// back as the scroll lands.
    public static func spreadSteps(index: Int, anchor: Int) -> Int {
        if index < anchor { return -min(anchor - index, maxSpreadSteps) }
        return min(max(index - anchor, 0), maxSpreadSteps)
    }

    /// How many rows behind the scroll anchor this row is, capped so a jump
    /// across the whole song does not become a very long staircase.
    public static func steps(index: Int, anchor: Int, delta: Double) -> Int {
        guard delta != 0 else { return 0 }
        let raw = delta > 0 ? index - anchor : anchor - index
        return min(max(raw, 0), maxSteps)
    }

    /// A light spring for a long pause, a tighter one when lines come quickly.
    public static func spring(distance: Int, gap: Double) -> Spring {
        let longestDelay = min(maxDelay, max(0.04, gap * 0.35))
        let delay = min(Double(min(max(distance, 0), maxSteps)) * stepDelay, longestDelay)
        let tightness = min(max((gap - 1.0) / 1.5, 0), 1)
        let damping = 0.80 - 0.12 * tightness
        let response = min(0.5, max(0.26, gap * 0.28))
        return Spring(response: response, dampingFraction: damping, delay: delay)
    }

    /// The share of the travel finished at `elapsed`: 0 at the old line and 1
    /// at the new line. A damped spring passes 1 a little, which is the
    /// overshoot the row shows before it rests.
    public static func progress(elapsed: Double, spring: Spring) -> Double {
        let time = elapsed - spring.delay
        guard time > 0 else { return 0 }

        let damping = min(max(spring.dampingFraction, 0.05), 0.95)
        let response = max(spring.response, 0.05)
        let omega = 2 * Double.pi / response
        let dampedOmega = omega * (1 - damping * damping).squareRoot()
        let decay = exp(-damping * omega * time)
        let value = 1 - decay * (
            cos(dampedOmega * time)
                + (damping * omega / dampedOmega) * sin(dampedOmega * time)
        )
        return max(0, value)
    }

    /// How far a row still is from its final place, in points. It starts at
    /// `drop`, crosses zero at the overshoot and ends at 0. This is the value
    /// the UI offsets must match, so a test can prove the curve starts and
    /// comes home without a device.
    public static func restingOffset(drop: Double, elapsed: Double, spring: Spring) -> Double {
        drop * (1 - progress(elapsed: elapsed, spring: spring))
    }

    /// Long enough for the slowest row to finish its overshoot, so the view
    /// can clear the offsets without snapping a row that is still moving.
    public static func settleTime(spring: Spring) -> Double {
        spring.delay + spring.response * 3.4 + 0.45
    }
}

/// Decides which lyric line is active and how long a view can sleep before
/// the next line starts. The lyric sheet wakes at line boundaries instead of
/// polling the audio clock on every frame.
public enum LyricLineClock {
    public struct Step: Equatable {
        /// Index of the active line, or nil before the first line starts.
        public let line: Int?
        /// Seconds until the next line starts. Nil while paused or when no
        /// later line follows.
        public let wait: Double?

        public init(line: Int?, wait: Double?) {
            self.line = line
            self.wait = wait
        }
    }

    /// Start times must be in ascending order. The wait is never shorter than
    /// ten milliseconds, so a clock that wakes a hair early cannot spin.
    public static func step(
        timestamps: [Double],
        time: Double,
        isPlaying: Bool
    ) -> Step {
        let line = lineIndex(timestamps: timestamps, time: time)
        guard isPlaying, let next = nextTimestamp(after: time, timestamps: timestamps) else {
            return Step(line: line, wait: nil)
        }
        return Step(line: line, wait: max(0.01, next - time))
    }

    /// Index of the last start time at or before `time`.
    public static func lineIndex(timestamps: [Double], time: Double) -> Int? {
        var low = 0
        var high = timestamps.count - 1
        var result: Int?

        while low <= high {
            let middle = (low + high) / 2
            if timestamps[middle] <= time {
                result = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }

        return result
    }

    /// The first start time strictly after `time`.
    public static func nextTimestamp(after time: Double, timestamps: [Double]) -> Double? {
        let index: Int
        if let current = lineIndex(timestamps: timestamps, time: time) {
            index = current + 1
        } else {
            index = 0
        }
        guard timestamps.indices.contains(index) else { return nil }
        return timestamps[index]
    }
}

/// The three visual states of a karaoke word. Upcoming and finished words do
/// not depend on the clock, so only the live word needs a new body per tick.
public enum KaraokePhase: Equatable {
    case upcoming
    case live(TimeInterval)
    case finished
}

public enum KaraokeTiming {
    /// How long a letter keeps glowing after its syllable ends.
    public static let glowTail: Double = 0.30

    public static func phase(start: Double, end: Double, time: Double) -> KaraokePhase {
        if time <= start { return .upcoming }
        if time >= end + glowTail { return .finished }
        return .live(time)
    }
}
