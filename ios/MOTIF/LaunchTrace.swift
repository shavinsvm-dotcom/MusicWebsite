import Foundation

/// A small breadcrumb for first-open crashes. The stage is written
/// synchronously, and the previous run's stage is kept only when that run
/// never reached the ten-second mark. The next launch can show it without a
/// console or a crash report.
enum LaunchTrace {
    private static let stageKey = "motif.launch.stage"
    private static let priorKey = "motif.launch.priorStage"
    private static let runningKey = "motif.launch.running"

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
