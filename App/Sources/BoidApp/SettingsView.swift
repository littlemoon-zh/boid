#if os(macOS)
import SwiftUI

/// boid > Settings… (⌘,). For now: language and updates.
struct SettingsView: View {
    @Environment(Updater.self) private var updater
    @AppStorage("boid.language") private var language = AppLanguage.system.rawValue

    var body: some View {
        Form {
            Section("General") {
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
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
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
