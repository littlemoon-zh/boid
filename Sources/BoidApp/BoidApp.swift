#if os(macOS)
import AppKit
import SwiftUI

@main
struct BoidApp: App {
    @State private var model = AppModel()

    init() {
        // `swift run BoidApp` starts a plain executable; make it a regular,
        // focusable app with a Dock icon and menu bar.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("boid") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowToolbarStyle(.unifiedCompact)
    }
}
#else
/// BoidApp is a SwiftUI app and only runs on macOS. On Linux this target
/// builds to a stub so that `swift build` works for the whole package.
@main
enum BoidAppStub {
    static func main() {
        print("BoidApp requires macOS. Use `boidctl` on this platform.")
    }
}
#endif
