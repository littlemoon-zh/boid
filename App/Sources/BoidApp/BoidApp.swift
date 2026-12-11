#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

@main
struct BoidApp: App {
    @State private var model = AppModel()
    @State private var updater = Updater()

    init() {
        // `swift run BoidApp` starts a plain executable; make it a regular,
        // focusable app with a Dock icon and menu bar.
        NSApplication.shared.setActivationPolicy(.regular)
        // The CI smoke test also looks at the dark theme.
        if DemoMode.isRequested(), let look = ProcessInfo.processInfo.environment["BOID_APPEARANCE"] {
            NSApplication.shared.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("boid") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.isEnabled)
            }
            // There is no New Session dialog: ⌘N goes to the project's message box.
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }
                    .keyboardShortcut("n")
                Button("Add Project…") { model.chooseProjectFolder() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .sidebar) {
                Button("Bots") { model.toggleBots() }
                    .keyboardShortcut("b")
            }
        }

        Settings {
            SettingsView()
                .environment(updater)
                .environment(model)
        }
    }
}
#endif
