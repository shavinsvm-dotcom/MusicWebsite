import Foundation

/// A small breadcrumb for first-open crashes. The stage is written
/// synchronously, and the previous run's stage is kept only when that run
/// never reached the ten-second mark. The next launch can show it without a
/// console or a crash report.
enum LaunchTrace {
    private static let stageKey = "motif.launch.stage"
    private static let priorKey = "motif.launch.priorStage"
    private static let runningKey = "motif.launch.running"
    private static let timingsKey = "motif.launch.timings"

    /// Starts a measured stage. Pair it with `end(_:since:)`.
    static func begin(_ name: String) -> CFAbsoluteTime {
        CFAbsoluteTimeGetCurrent()
    }

    /// Records one measured stage in milliseconds for the next run to read.
    /// One timestamp per stage, so it also works on a release build.
    static func end(_ name: String, since start: CFAbsoluteTime) {
        let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        var timings = UserDefaults.standard.dictionary(forKey: timingsKey) as? [String: Double] ?? [:]
        timings[name] = (milliseconds * 10).rounded() / 10
        UserDefaults.standard.set(timings, forKey: timingsKey)
    }

    /// The measured stages of the last run, in milliseconds.
    static func timings() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: timingsKey) as? [String: Double] ?? [:]
    }

    static func start() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: runningKey),
           let stage = defaults.string(forKey: stageKey) {
            defaults.set(stage, forKey: priorKey)
        } else {
            defaults.removeObject(forKey: priorKey)
        }
        defaults.set(true, forKey: runningKey)
        mark("app start")
    }

    static func mark(_ stage: String) {
        UserDefaults.standard.set(stage, forKey: stageKey)
    }

    static func finish() {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: runningKey)
        defaults.removeObject(forKey: priorKey)
        defaults.removeObject(forKey: stageKey)
    }

    static func priorStage() -> String? {
        UserDefaults.standard.string(forKey: priorKey)
    }
}
