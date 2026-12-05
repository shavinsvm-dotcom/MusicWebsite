import SwiftUI

@main
struct MOTIFApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        LaunchTrace.start()
        MotifHaptics.prepare()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
