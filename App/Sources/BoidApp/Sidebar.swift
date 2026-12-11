#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// Projects with their sessions (newest first), then bots, then Settings.
/// Rows are drawn here rather than by `List` so a selected session looks like
/// the mock in both themes.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    /// Projects showing all their sessions, not just the latest few.
    @State private var showAll: Set<String> = []
    private let visibleCount = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SidebarHeader(title: "Projects", addHelp: "Add Project…") { model.chooseProjectFolder() }
                    if model.projects.isEmpty {
                        Text("No projects yet")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text3)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    ForEach(model.projects) { project in
                        ProjectRow(project: project)
                        sessionRows(model.sessions(in: project.id), key: project.id)
                    }
                    let loose = model.looseSessions
                    if !loose.isEmpty {
                        SidebarHeader(title: "Other Sessions")
                            .padding(.top, 8)
                        sessionRows(loose, key: "")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeader(title: "Bots", addHelp: "New Bot…") { model.botSheet = BotSheetRequest() }
                if model.bots.isEmpty {
                    SidebarButtonRow(icon: "plus", title: "New Bot") { model.botSheet = BotSheetRequest() }
                }
                ForEach(model.bots) { bot in
                    BotRow(bot: bot)
                }
                SettingsLink {
                    SidebarRowLabel(icon: "gearshape", title: "Settings")
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .background(Theme.sidebar)
    }

    @ViewBuilder
    private func sessionRows(_ sessions: [Session], key: String) -> some View {
        let sorted = sessions.sorted { $0.createdAt > $1.createdAt }
        let selectedIndex = sorted.firstIndex { model.selection == .session($0.id) } ?? 0
        let expanded = showAll.contains(key) || selectedIndex >= visibleCount
        ForEach(expanded ? sorted : Array(sorted.prefix(visibleCount))) { session in
            SessionRow(session: session)
        }
        if sorted.count > visibleCount {
            Button {
                if showAll.contains(key) { showAll.remove(key) } else { showAll.insert(key) }
            } label: {
                Group {
                    if expanded {
                        Text("Show less")
                    } else {
                        Text("Show all \(sorted.count)")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
                .padding(.leading, 26)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// "Projects  +" over a group of rows.
private struct SidebarHeader: View {
    let title: LocalizedStringKey
    var addHelp: LocalizedStringKey?
    var add: (() -> Void)?

    var body: some View {
        HStack {
            SectionLabel(title)
            Spacer()
            if let add, let addHelp {
                Button(action: add) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(addHelp)
                .accessibilityLabel(Text(addHelp))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

private struct SidebarRowLabel: View {
    let icon: String
    let title: LocalizedStringKey
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .frame(width: 16)
            Text(title)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text2)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RowFill(selected: false, hovering: hovering))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct SidebarButtonRow: View {
    let icon: String
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SidebarRowLabel(icon: icon, title: title)
        }
        .buttonStyle(.plain)
    }
}

struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var hovering = false

    var body: some View {
        let selected = model.selection == .project(project.id)
        let needsYou = model.sessions(in: project.id).contains { $0.status == .waitingHuman }
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 12))
                .foregroundStyle(Theme.text3)
                .frame(width: 16)
            Text(verbatim: project.name)
                .fontWeight(.medium)
                .lineLimit(1)
            Spacer(minLength: 4)
            if needsYou {
                Circle().fill(Theme.warn).frame(width: 7, height: 7)
                    .help("A session needs you")
            }
            if hovering {
                Button {
                    model.newSession(in: project)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Session in This Project")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RowFill(selected: selected, hovering: hovering, strong: false))
        .contentShape(Rectangle())
        .onTapGesture { model.select(.project(project.id)) }
        .onHover { hovering = $0 }
        .padding(.top, 4)
        .contextMenu {
            Button("New Session") { model.newSession(in: project) }
            Button("Project Settings…") { model.settingsProject = project }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
            Divider()
            Button("Remove from boid") { Task { await model.removeProject(project.id) } }
        }
        .accessibilityAddTraits(.isButton)
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let session: Session
    @State private var hovering = false

    var body: some View {
        let selected = model.selection == .session(session.id)
        let onAccent = selected && scheme == .light
        HStack(spacing: 8) {
            StatusMark(status: session.status, onAccent: onAccent)
            Text(verbatim: session.title)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let bot = model.bot(session.botID) {
                BotAvatar(name: bot.name, size: 14)
                    .help(Text("Started by \(bot.name)"))
            }
            AgentGlyph(agent: session.agent, size: 14, onAccent: onAccent)
        }
        .font(.system(size: 13))
        .foregroundStyle(onAccent ? Color.white : (selected ? Color.primary : Theme.text2))
        .padding(.leading, 26)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(RowFill(selected: selected, hovering: hovering, bar: true))
        .contentShape(Rectangle())
        .onTapGesture { model.select(.session(session.id)) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workdir)) }
            if let externalID = session.externalID {
                Button("Copy Resume Command") { copyResumeCommand(session, externalID: externalID) }
            }
            if session.status == .running {
                Divider()
                Button("Stop") { Task { await model.stop(session.id) } }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct BotRow: View {
    @Environment(AppModel.self) private var model
    let bot: Bot
    @State private var hovering = false

    var body: some View {
        let selected = model.showBots && model.selectedBot?.id == bot.id
        HStack(spacing: 8) {
            BotAvatar(name: bot.name, size: 16)
            Text(verbatim: bot.name).lineLimit(1)
            Spacer(minLength: 4)
            if model.busyBots.contains(bot.id) {
                ProgressView().controlSize(.mini)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RowFill(selected: selected, hovering: hovering, strong: false))
        .contentShape(Rectangle())
        .onTapGesture { model.openBot(bot.id) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit \(bot.name)…") { model.botSheet = BotSheetRequest(existing: bot) }
            Divider()
            Button("Delete Bot", role: .destructive) { model.confirmDeleteBot = bot }
        }
        .accessibilityAddTraits(.isButton)
    }
}

/// `cd <folder> && claude --resume <id>` on the clipboard.
func copyResumeCommand(_ session: Session, externalID: String) {
    let line = "cd \(CommandSpec.quote(session.workdir)) && "
        + session.agent.interactiveResumeCommand(externalID: externalID)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(line, forType: .string)
}
#endif
