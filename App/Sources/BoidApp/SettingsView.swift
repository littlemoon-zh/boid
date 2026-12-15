#if os(macOS)
import BoidCore
import SwiftUI

enum Appearance: String {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
struct SettingsView: View {
    @Environment(Updater.self) private var updater
    @Environment(AppModel.self) private var model
    @AppStorage("boid.appearance") private var appearance = Appearance.system
    @AppStorage("boid.language") private var language = AppLanguage.system.rawValue

    var body: some View {
        Form {
            Section("General") {
                Picker("Appearance", selection: $appearance) {
                    Text("System Default").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                }
                .pickerStyle(.segmented)
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { option in
                        option.label.tag(option.rawValue)
                    }
                }
                .onChange(of: language) {
                    AppLanguage(rawValue: language)?.apply()
                }
                Text("Takes effect after you restart boid.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                if model.bots.isEmpty {
                    Text("No bots yet. Create one from the Bots panel in the main window.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.bots) { bot in
                    Picker(selection: Binding(
                        get: { bot.proactivity },
                        set: { value in
                            var updated = bot
                            updated.proactivity = value
                            Task { await model.update(updated) }
                        }
                    )) {
                        ForEach(Proactivity.allCases) { Text($0.label).tag($0) }
                    } label: {
                        Text(verbatim: bot.name)
                    }
                    .contextMenu {
                        Button("Delete Bot", role: .destructive) { Task { await model.removeBot(bot.id) } }
                    }
                }
            } header: {
                Text("Bots")
            } footer: {
                Text("Report: tells you, never starts work. Suggest: asks before starting. Act: opens sessions within your rules. At every level, spending money, deleting and pushing to main need your OK.")
            }
            Section("Updates") {
                LabeledContent {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.isEnabled)
                } label: {
                    Text("Version \(updater.currentVersion)")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 430)
        .tint(Theme.accent)
    }
}

/// The app follows the system language unless the user picks one here.
/// The choice is stored the standard macOS way, as this app's AppleLanguages.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    /// Language names are shown in their own language, as macOS does.
    var label: Text {
        switch self {
        case .system: return Text("System Default")
        case .english: return Text(verbatim: "English")
        case .simplifiedChinese: return Text(verbatim: "简体中文")
        }
    }

    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }
}
#endif
