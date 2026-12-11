#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// Projects and sessions on the left, the selected project or session in the
/// middle, and the bot chat on the right when it is open (⌘B).
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            DetailView()
        }
        .inspector(isPresented: $model.showBots) {
            BotPanel()
                .inspectorColumnWidth(min: 300, ideal: 340, max: 520)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.toggleBots()
                } label: {
                    Label("Bots", systemImage: model.showBots ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                }
                .help("Bots (⌘B)")
            }
        }
        .toolbarBackground(Theme.background, for: .windowToolbar)
        .sheet(item: $model.botSheet) { request in
            BotSheet(request: request)
                .environment(model)
        }
        .sheet(item: $model.settingsProject) { project in
            ProjectSettingsSheet(projectID: project.id)
                .environment(model)
        }
        .confirmationDialog(
            Text("Delete \(model.confirmDeleteBot?.name ?? "")?"),
            isPresented: Binding(get: { model.confirmDeleteBot != nil }, set: { if !$0 { model.confirmDeleteBot = nil } }),
            presenting: model.confirmDeleteBot
        ) { bot in
            Button("Delete Bot", role: .destructive) { Task { await model.removeBot(bot.id) } }
        } message: { _ in
            Text("Its chat and memory are deleted. Sessions it opened stay.")
        }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { url in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
            for folder in folders {
                Task { await model.addProject(at: folder) }
            }
            return !folders.isEmpty
        }
        .overlay(alignment: .bottom) {
            if let error = model.errorMessage {
                ErrorToast(message: error) { model.errorMessage = nil }
                    .padding(16)
            }
        }
        .tint(Theme.accent)
    }
}

/// What the middle shows for the current selection.
struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.selection {
            case .session?:
                if let session = model.selectedSession {
                    SessionView(session: session)
                        .id(session.id)
                } else {
                    WelcomeView()
                }
            case .project(let id)?:
                if let project = model.project(id) {
                    ProjectHome(project: project)
                        .id(project.id)
                } else {
                    WelcomeView()
                }
            case nil:
                WelcomeView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

private struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Theme.bad)
            Text(verbatim: message)
                .font(.system(size: 12))
                .lineLimit(4)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.text3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.strongLine))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}
#endif
