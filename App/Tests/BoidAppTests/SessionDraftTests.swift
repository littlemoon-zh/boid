import BoidCore
import Foundation
import Testing
@testable import BoidApp

@MainActor
struct SessionDraftTests {
    private let project = Project(name: "Test", path: "/test")

    private func withPreferences(_ body: (SessionModelPreferences) -> Void) {
        let suite = "boid.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(SessionModelPreferences(defaults: defaults))
    }

    @Test func standaloneDraftKeepsTextAndModelWhenMovingBetweenFolders() {
        withPreferences { prefs in
            let draft = SessionDraft(project: nil, preferences: prefs)
            #expect(draft.project == nil && !draft.canIsolate)
            draft.options.prompt = "Research color science"
            draft.chooseModel("opus", effort: .xhigh)
            draft.options.startedBy = "general"
            var repo = project
            repo.defaultPermission = .readOnly
            draft.changeProject(to: repo)
            #expect(draft.options.permission == .readOnly)
            #expect(draft.options.startedBy == Address.you)
            draft.options.isolation = .worktree
            draft.changeProject(to: nil)
            #expect(draft.options.project == nil && draft.options.isolation == .folder)
            #expect(draft.options.model == "opus" && draft.options.effort == .xhigh)
            #expect(draft.options.preparedForSend()?.prompt == "Research color science")
        }
    }

    @Test func remembersIndependentPairsBeforeSending() {
        withPreferences { prefs in
            let draft = SessionDraft(project: project, preferences: prefs)
            draft.chooseModel("claude-opus-5-5", effort: .xhigh)
            draft.options.permission = .full
            draft.switchAgent(to: .codex)
            #expect(draft.options.model == nil && draft.options.effort == nil)
            draft.chooseModel("gpt-6.3-astra", effort: .low)
            draft.switchAgent(to: .claudeCode)
            #expect(draft.options.model == "claude-opus-5-5" && draft.options.effort == .xhigh)

            let next = SessionDraft(project: project, preferences: .init(defaults: prefs.defaults))
            #expect(next.options.model == "claude-opus-5-5" && next.options.effort == .xhigh)
            #expect(next.options.permission == project.defaultPermission)
            next.switchAgent(to: .codex)
            #expect(next.options.model == "gpt-6.3-astra" && next.options.effort == .low)
            next.switchAgent(to: .antigravity)
            next.chooseModel("gemini-4-neon-high", effort: .high)
            #expect(prefs.choice(for: .antigravity) == .init(model: "gemini-4-neon-high", effort: .high))
        }
    }

    @Test func handoffPickerPreservesUserNotesAndContext() {
        withPreferences { prefs in
            let source = Session(goalID: nil, title: "Check", agent: .claudeCode, workdir: "/test")
            let draft = SessionDraft(project: nil, preferences: prefs, source: source, context: "original")
            let review = draft.options.prompt
            draft.options.prompt += "\n\nCheck the diff first."
            draft.purpose = .continueTask
            #expect(draft.options.prompt == SessionDraft.Purpose.continueTask.instruction + "\n\nCheck the diff first.")
            draft.purpose = .review
            #expect(draft.options.prompt == review + "\n\nCheck the diff first.")
            #expect(draft.handoffContext == "original")
            #expect(draft.options.permission == .readOnly)
        }
    }

    @Test func restoresHistoryOnceAndHonorsReset() {
        withPreferences { prefs in
            var user = Session(goalID: nil, title: "Work", agent: .claudeCode, model: "opus",
                               workdir: "/test", effort: .xhigh)
            var bot = user
            bot.startedBy = "bot"
            bot.model = "bot-model"
            bot.updatedAt = .distantFuture
            var older = user
            older.updatedAt = .distantPast
            older.model = "old-model"
            prefs.seed(from: [bot, user, older])
            #expect(prefs.choice(for: .claudeCode) == .init(model: "opus", effort: .xhigh))
            let draft = SessionDraft(project: project, preferences: prefs)
            draft.chooseModel(nil, effort: nil)
            user.updatedAt = .now
            prefs.seed(from: [user])
            #expect(prefs.choice(for: .claudeCode) == .init(model: nil, effort: nil))
        }
    }

    @Test func respectsPinnedModelsAndKeepsDemoSeparate() {
        withPreferences { prefs in
            prefs.remember("my-model", effort: .high, for: .claudeCode)
            var configured = project
            configured.defaultEffort = .low
            let fallback = SessionDraft(project: configured, preferences: prefs)
            #expect(fallback.options.model == "my-model" && fallback.options.effort == .high)
            configured.defaultModel = "sonnet"
            let pinned = SessionDraft(project: configured, preferences: prefs)
            #expect(pinned.options.model == "sonnet" && pinned.options.effort == .low)
            let demo = SessionModelPreferences(defaults: prefs.defaults, demo: true)
            #expect(demo.choice(for: .claudeCode) == nil)
            demo.remember("demo", effort: nil, for: .claudeCode)
            #expect(prefs.choice(for: .claudeCode)?.model == "my-model")
        }
    }
}
