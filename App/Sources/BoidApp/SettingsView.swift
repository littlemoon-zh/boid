#if os(macOS)
import BoidCore
import SwiftUI

enum Appearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

struct SettingsView: View {
    @Environment(Updater.self) private var updater
    @Environment(AppModel.self) private var model
    @AppStorage("boid.appearance") private var appearance = Appearance.system
    @AppStorage("boid.language") private var language = AppLanguage.system.rawValue
    @AppStorage(ChatLayout.sizeKey) private var textSize = ChatLayout.defaultSize
    @AppStorage(RunningShortcuts.key) private var returnAction = RunningShortcuts.initial

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    themes
                    HStack {
                        Text("Chat text size")
                        Spacer()
                        Picker("Chat text size", selection: $textSize) {
                            ForEach(ChatLayout.sizes, id: \.self) { size in
                                if size == ChatLayout.defaultSize {
                                    Text("\(size) pt (Default)").tag(size)
                                } else {
                                    Text(verbatim: "\(size) pt").tag(size)
                                }
                            }
                        }
                        .settingsPicker()
                    }
                    runningMessages
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Language")
                            Text("Takes effect after you restart boid.")
                                .font(.callout).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Picker("Language", selection: $language) {
                            ForEach(AppLanguage.allCases) { option in
                                option.label.tag(option.rawValue)
                            }
                        }
                        .settingsPicker()
                        .onChange(of: language) { AppLanguage(rawValue: language)?.apply() }
                    }
                    Hairline()
                    if !model.isDemo {
                        AccountsView()
                        Hairline()
                    }
                    bots
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
            }
            Hairline()
            HStack(spacing: 9) {
                SwiftMark().frame(width: 18)
                if updater.isEnabled {
                    Text("Version \(updater.currentVersion)")
                    Spacer()
                    Button("Check for Updates…") { updater.checkForUpdates() }
                } else {
                    Text("Local build")
                    Spacer()
                    Text("Automatic updates are off")
                }
            }
            .font(.callout).foregroundStyle(Theme.muted)
            .padding(.horizontal, 28).frame(height: 50)
            .background(Theme.panel)
        }
        .frame(width: 520, height: 468)
        .font(.system(size: 13))
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
    }

    private var runningMessages: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Return while an agent is running")
                Spacer()
                Picker("Return while an agent is running", selection: $returnAction) {
                    Text("Queue").tag(MessageDelivery.queue)
                    Text("Steer").tag(MessageDelivery.steer)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 164)
            }
            Group {
                if returnAction == .queue {
                    Text("↩ queues the message for the next turn. ⌘↩ steers the current turn.")
                } else {
                    Text("↩ steers the current turn. ⌘↩ queues the message for the next turn.")
                }
            }
            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var themes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Appearance").fontWeight(.medium).accessibilityAddTraits(.isHeader)
            HStack(spacing: 16) {
                ForEach(Appearance.allCases, id: \.self) { option in
                    let selected = appearance == option
                    Button {
                        appearance = option
                    } label: {
                        VStack(spacing: 8) {
                            ThemePreview(option: option)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(selected ? Theme.accent : Theme.ink.opacity(0.1),
                                                      lineWidth: selected ? 1.5 : 0.5)
                                }
                            Text(option.label)
                                .font(.callout)
                                .foregroundStyle(selected ? Theme.accent : Theme.muted)
                                .overlay(alignment: .trailing) {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.accent).offset(x: 16)
                                    }
                                }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(option.label))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var bots: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bots").fontWeight(.medium).accessibilityAddTraits(.isHeader)
            if model.bots.isEmpty {
                Text("No bots yet. Create one from the Bots panel in the main window.")
                    .font(.callout).foregroundStyle(Theme.muted)
            } else {
                ForEach(model.bots) { bot in
                    HStack(spacing: 10) {
                        BotAvatar(size: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: bot.name).lineLimit(1).truncationMode(.middle)
                            Text(bot.proactivity.explanation)
                                .font(.callout).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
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
                        .settingsPicker()
                    }
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Delete Bot", role: .destructive) { Task { await model.removeBot(bot.id) } }
                    }
                }
                Text("Spending, deletions and pushes to main always need your approval.")
                    .font(.callout).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    func settingsPicker() -> some View {
        labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.borderless)
            .menuStyle(.borderlessButton)
            .tint(Theme.muted)
            .fixedSize()
            .frame(minHeight: 24)
    }
}

private struct ThemePreview: View {
    let option: Appearance

    var body: some View {
        ZStack {
            window(dark: option == .dark)
            if option == .system {
                window(dark: true).mask {
                    HStack(spacing: 0) { Color.clear; Color.black }
                }
            }
        }
        .frame(height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private func window(dark: Bool) -> some View {
        let ink = dark ? Color.white : Color.black
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(0..<3) { _ in Circle().frame(width: 3, height: 3) }
                }
                .foregroundStyle(ink.opacity(0.25))
                Capsule().fill(Theme.orange.opacity(0.6)).frame(height: 4)
                Capsule().fill(ink.opacity(0.13)).frame(height: 3)
                Spacer(minLength: 0)
            }
            .padding(6).frame(width: 32).background(ink.opacity(0.045))
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(ink.opacity(0.35)).frame(width: 23, height: 4)
                Capsule().fill(ink.opacity(0.14)).frame(height: 3)
                Capsule().fill(ink.opacity(0.14)).frame(width: 34, height: 3)
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 3).stroke(ink.opacity(0.16)).frame(height: 10)
            }
            .padding(8)
        }
        .frame(width: 98, height: 54)
        .background(dark ? Color(white: 0.19) : .white)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: dark ? 0.095 : 0.94))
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
