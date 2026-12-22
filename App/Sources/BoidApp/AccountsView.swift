#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var removing: Account?
    @State private var retry = Set<AgentKind>()
    @State private var failure: String?
    @State private var saving = false

    private static let agents: [AgentKind] = [.claudeCode, .codex]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Accounts").fontWeight(.medium).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add Profile…") { adding = true }
            }
            Text("New sessions use the least busy available profile for each agent. With no profiles, the CLI default applies. Existing conversations keep their original login.")
                .font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Self.agents) { agent in
                let profiles = model.accounts.filter { !$0.isRemoved && $0.agent == agent }
                if !profiles.isEmpty {
                    profileGroup(agent, profiles)
                }
            }
            if let failure { Text(verbatim: failure).foregroundStyle(Theme.red).font(.callout) }
        }
        .disabled(saving || model.store == nil)
        .task(id: model.accounts) { await reload() }
        .sheet(isPresented: $adding) {
            AddProfileView { await reload() }
        }
        .alert("Remove profile?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { profile in
            Button("Remove", role: .destructive) { change { try await $0.removeAccount(profile.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text("Sessions using \(profile.name) will need this profile again to resume. Its files and login stay on disk.")
        }
    }

    private func profileGroup(_ agent: AgentKind, _ profiles: [Account]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                AgentBadge(agent: agent, size: 16)
                Text(verbatim: agent.displayName).fontWeight(.medium)
            }
            TimelineView(.everyMinute) { timeline in
                ForEach(profiles) { account in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: account.name).lineLimit(1)
                            Text(verbatim: account.configDir).lineLimit(1).truncationMode(.middle)
                                .help(account.configDir).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 4)
                        status(account, at: timeline.date).font(.callout).foregroundStyle(Theme.muted)
                        Menu {
                            if account.state == .paused {
                                Button("Resume Profile") { change { try await $0.setAccountState(account.id, .available) } }
                            } else {
                                if !account.isAvailable(at: timeline.date) {
                                    Button("Clear Cooldown") { change { try await $0.setAccountState(account.id, .available) } }
                                }
                                Button("Pause Profile") { change { try await $0.setAccountState(account.id, .paused) } }
                            }
                            Divider()
                            Button("Remove Profile…", role: .destructive) { removing = account }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 22, height: 22)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(Text("Manage \(account.name)"))
                    }
                }
            }
            if profiles.count > 1 {
                Hairline()
                Toggle("Retry with another profile", isOn: Binding(
                    get: { retry.contains(agent) },
                    set: { value in change { try await $0.setAccountFailover(value, for: agent) } }
                )).toggleStyle(.switch).controlSize(.small)
                Text("If a quota limit blocks the first prompt before any work, Boid may send it and its context once to another profile. Only enable this for logins that can share data.")
                    .foregroundStyle(Theme.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func status(_ account: Account, at date: Date) -> some View {
        if account.state == .paused { Text("Paused") }
        else if !account.directoryExists { Text("Folder missing") }
        else if account.isAvailable(at: date) { Text("Enabled") }
        else if let reset = account.cooldownUntil {
            Text("Try again \(reset, style: .relative)")
        } else { Text("Cooling down") }
    }

    private func change(_ action: @escaping @MainActor (BoidStore) async throws -> Void) {
        guard let store = model.store, !saving else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await action(store)
                await model.refresh()
                await reload()
            } catch { failure = String(describing: error) }
        }
    }

    private func reload() async {
        guard let store = model.store else { return }
        do {
            var enabled = Set<AgentKind>()
            for agent in Self.agents where try await store.accountFailover(for: agent) {
                enabled.insert(agent)
            }
            if !Task.isCancelled { retry = enabled }
        } catch { failure = String(describing: error) }
    }
}

private struct AddProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var agent = AgentKind.claudeCode
    @State private var name = ""
    @State private var folder = ""
    @State private var failure: String?
    @State private var saving = false
    let saved: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Profile").font(.headline)
            Picker("Agent", selection: $agent) {
                ForEach([AgentKind.claudeCode, .codex]) { provider in
                    Text(verbatim: provider.displayName).tag(provider)
                }
            }.pickerStyle(.segmented).labelsHidden()
            TextField("Profile name (optional)", text: $name)
            HStack {
                TextField("CLI profile folder", text: $folder)
                Button("Choose…") { chooseFolder() }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Choose a trusted folder you already use with this CLI. Sign in separately in Terminal, for example")
                Text(verbatim: agent == .claudeCode
                    ? "CLAUDE_CONFIG_DIR=~/.claude-work claude auth login"
                    : "CODEX_HOME=~/.codex-work codex login")
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("Boid stores the folder path. The CLI manages credentials. Adding a profile turns automatic retries off.")
            }
            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if let failure { Text(verbatim: failure).foregroundStyle(Theme.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Profile") {
                    guard let store = model.store else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await store.registerProfile(agent: agent, name: name, configDir: folder)
                            await model.refresh()
                            await saved()
                            dismiss()
                        } catch ProfileError.duplicate {
                            failure = String(localized: "This profile folder is already in use.")
                        } catch ProfileError.invalidDirectory {
                            failure = String(localized: "Choose an existing CLI profile folder.")
                        } catch { failure = String(describing: error) }
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(folder.isEmpty)
            }
        }
        .padding(24).frame(width: 448).disabled(saving)
        .background(Theme.canvas)
        .onChange(of: agent) { folder = ""; failure = nil }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}
#endif
