#if os(macOS)
import BoidCore
import SwiftUI

/// Shared by the first message, follow-ups, bots and project defaults. The
/// model ID and its compatible effort are always changed together.
struct ModelControls: View {
    @Environment(AppModel.self) private var app
    let agent: AgentKind
    let model: String?
    let effort: Effort?
    var session: Session? = nil
    var inForm = false
    var showModels = 0
    var willChoose: () -> Void = {}
    var didChoose: () -> Void = {}
    let update: (String?, Effort?) -> Void
    @State private var choosing = false
    @State private var custom = false
    @State private var customName = ""

    private var source: ModelSource {
        let dir = app.accounts.first { $0.id == session?.accountID && $0.agent == agent }?.configDir
        return ModelSource(agent: agent, configDir: dir)
    }

    private var catalog: ModelCatalog { app.models.catalog(source) }
    private var selected: ModelOption? { catalog.option(for: model) }
    private var name: String { selected?.name ?? model ?? String(localized: "Default model") }
    private var levels: [Effort] { catalog.efforts(for: model) }
    private var variant: Bool { selected?.variants.isEmpty == false }

    var body: some View {
        Group {
            if inForm {
                LabeledContent("Model") { modelButton }
                if !levels.isEmpty {
                    LabeledContent("Thinking Effort") { effortMenu }
                }
            } else {
                HStack(spacing: 13) {
                    modelButton
                    if !levels.isEmpty { effortMenu }
                }
                .font(.callout.weight(.medium))
                .tint(Theme.ink)
            }
        }
        .onChange(of: showModels) { willChoose(); choosing = true }
        .task(id: source) { await app.models.load(source, demo: app.isDemo) }
        .alert("Model Name", isPresented: $custom) {
            TextField("Model", text: $customName)
            Button("Use") {
                let value = customName.trimmingCharacters(in: .whitespacesAndNewlines)
                choose(value.isEmpty ? nil : value)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any name the CLI accepts with --model.")
        }
    }

    private var modelButton: some View {
        Button { willChoose(); choosing.toggle() } label: {
            HStack(spacing: 5) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 5).frame(height: 25)
        }
        .buttonStyle(QuietButton(selected: choosing))
        .help(Text(verbatim: model ?? String(localized: "Select model")))
        .accessibilityLabel(Text("Model") + Text(verbatim: ", " + name))
        .onChange(of: choosing) { _, visible in
            if !visible && !custom { didChoose() }
        }
        .onChange(of: custom) { _, visible in
            if !visible { didChoose() }
        }
        .popover(isPresented: $choosing) {
            ModelList(source: source, selection: model, choose: choose, other: {
                choosing = false
                customName = model ?? ""
                custom = true
            }, makeDefault: session.flatMap { current in
                app.project(current.projectID).map { project in
                    (project.name, {
                        choosing = false
                        Task { await app.makeDefault(from: current) }
                    })
                }
            })
        }
    }

    private var effortMenu: some View {
        Menu {
            Picker("Thinking Effort", selection: Binding(
                get: { effort },
                set: { next in
                    if let item = selected, variant {
                        let choice = item.selection(effort: next)
                        update(choice.model, choice.effort)
                    } else {
                        update(model, next)
                    }
                    didChoose()
                }
            )) {
                if !variant { Text("CLI Default").tag(Effort?.none) }
                ForEach(levels) { Text($0.label).tag(Effort?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(effort?.label ?? (inForm ? "CLI Default" : "Thinking Effort"), systemImage: "chart.bar.fill")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Thinking Effort")
    }

    private func choose(_ id: String?) {
        if let item = catalog.option(for: id) {
            let choice = item.selection(effort: effort)
            update(choice.model, choice.effort)
        } else {
            update(id, effort?.clamped(to: agent))
        }
        choosing = false
    }
}

private struct ModelList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let source: ModelSource
    let selection: String?
    let choose: (String?) -> Void
    let other: () -> Void
    let makeDefault: (String, () -> Void)?
    @State private var query = ""
    @State private var highlight: String?
    @FocusState private var focused: Bool

    private var loading: Bool { app.models.loading.contains(source) }
    private var catalog: ModelCatalog { app.models.catalog(source) }
    private var filtered: [ModelOption] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var options = catalog.options
        if let selection, catalog.option(for: selection) == nil {
            options.insert(.init(id: selection, name: selection, efforts: []), at: 0)
        }
        return options.filter { option in
            let keys = [option.name, option.id, option.alias ?? ""] + Array(option.variants.values)
            return term.isEmpty || keys.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Select model", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let id = highlight ?? filtered.first?.id { choose(id) }
                    }
                    .onExitCommand { dismiss() }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
                if loading {
                    ProgressView().controlSize(.small)
                } else if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Clear Search")
                } else if !app.isDemo {
                    IconButton(title: "Refresh Models", icon: "arrow.clockwise") {
                        Task { await app.models.load(source, demo: false, force: true) }
                    }
                }
            }
            .padding(.horizontal, 10).frame(height: 35)
            Hairline()
            VStack(spacing: 0) {
                if query.isEmpty {
                    Button { choose(nil) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("CLI Default")
                                Text("Follow CLI settings").font(.callout).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if selection == nil { checkmark }
                        }
                        .padding(.horizontal, 10).frame(height: 47)
                    }
                    .buttonStyle(QuietButton())
                }
                if app.models.failed.contains(source) {
                    Text(catalog.options.isEmpty ? "Couldn’t load models. Refresh or enter a model ID." : "Refresh failed. Showing the previous list.")
                        .font(.callout).foregroundStyle(Theme.gold).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true).padding(8)
                }
                if filtered.isEmpty && loading {
                    Text("Loading models…").foregroundStyle(Theme.muted).padding(12)
                } else if filtered.isEmpty && !query.isEmpty {
                    Text("No matching models").foregroundStyle(Theme.muted).padding(12)
                } else {
                    list
                }
            }
            // Keep the search field stationary while the CLI loads or a filter changes.
            .frame(height: 47 + (source.agent == .antigravity ? 8 : 9) * 29, alignment: .top)
            Hairline().padding(.vertical, 4)
            Button(action: other) {
                Label("Other Model…", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                    .padding(.horizontal, 10)
            }
            .buttonStyle(QuietButton())
            if let (name, action) = makeDefault {
                Button(action: action) {
                    Label("Make Default for \(name)", systemImage: "folder")
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(QuietButton())
            }
        }
        .padding(6).frame(width: 276)
        .font(.system(size: 13)).lineLimit(1).foregroundStyle(Theme.ink)
        .background(Theme.paper)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.ink.opacity(0.1)).allowsHitTesting(false))
        .task {
            // A popover attaches its own key window after the first layout pass.
            await Task.yield()
            focused = true
        }
        .onChange(of: query) { highlight = nil }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(filtered) { item in
                        let active = selection.map(item.matches) ?? false
                        Button { choose(item.id) } label: {
                            HStack(spacing: 7) {
                                Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                if item.recommended {
                                    Text("Recommended").font(.caption).foregroundStyle(Theme.muted)
                                }
                                if active { checkmark }
                            }
                            .padding(.horizontal, 10).frame(height: 29)
                        }
                        .buttonStyle(QuietButton(selected: highlight == item.id))
                        .help(Text(verbatim: item.id))
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(item.id)
                    }
                }
            }
            .scrollIndicatorsFlash(onAppear: true)
            .onAppear {
                if let item = catalog.option(for: selection) { proxy.scrollTo(item.id) }
            }
            .onChange(of: highlight) { _, value in
                if let value { proxy.scrollTo(value) }
            }
        }
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let values = filtered.map(\.id)
        guard !values.isEmpty else { return .ignored }
        let index = highlight.flatMap { values.firstIndex(of: $0) } ?? (step > 0 ? -1 : values.count)
        highlight = values[min(values.count - 1, max(0, index + step))]
        return .handled
    }
}
#endif
