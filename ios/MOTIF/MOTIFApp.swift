import SwiftUI

@main
struct MOTIFApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // The screenshot job stops each launch after a few seconds, which is
        // not a crash and must not raise the previous-launch alert next time.
        if !DemoMode.isEnabled {
            LaunchTrace.start()
        }
        MotifHaptics.prepare()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
