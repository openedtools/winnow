import SwiftUI

@main
struct WinnowPadApp: App {
    // The same defaults as the Mac app: write sidecars, move to the next photo after labeling.
    init() { Pref.register() }

    var body: some Scene {
        WindowGroup {
            RootView().preferredColorScheme(.dark)
        }
    }
}
