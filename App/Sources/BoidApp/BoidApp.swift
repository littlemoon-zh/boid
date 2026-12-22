#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

@main
struct BoidApp: App {
    @State private var model = AppModel()
    @State private var updater = Updater()
    @AppStorage("boid.appearance") private var appearance = Appearance.system

    private var language: Locale {
        if Bundle.main.preferredLocalizations.first == "zh-Hans" { return Locale(identifier: "zh_Hans") }
        return .autoupdatingCurrent
    }

    init() {
        if DemoMode.isRequested(), ProcessInfo.processInfo.environment["BOID_SMOKE_TEST"] == "1" {
            NSApplication.shared.setActivationPolicy(.accessory)
            return
        }
        // `swift run BoidApp` starts a plain executable; make it a regular,
        // focusable app with a Dock icon and menu bar.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("boid") {
            ContentView()
                .environment(model)
                .environment(\.locale, language)
                .preferredColorScheme(appearance.scheme)
                .frame(minWidth: 900, minHeight: 560)
                .ignoresSafeArea(.container, edges: .top)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.isEnabled)
            }
        }

        Settings {
            SettingsView()
                .environment(updater)
                .environment(model)
                .environment(\.locale, language)
                .preferredColorScheme(appearance.scheme)
        }
    }
}
#endif
