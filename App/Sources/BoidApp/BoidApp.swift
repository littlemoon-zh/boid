#if os(macOS)
import AppKit
import SwiftUI

@main
struct BoidApp: App {
    @State private var model = AppModel()
    @State private var updater = Updater()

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
