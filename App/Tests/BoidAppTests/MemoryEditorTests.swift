import BoidCore
import Foundation
import Testing
@testable import BoidApp

struct MemoryEditorTests {
    @Test func reviewedReplyNeverReplacesAnExistingFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var draft = MemoryDraft(suggestion: "A reply")
        #expect(draft.canSave && !draft.edited)
        draft.filename = "Preferences"
        try draft.save(in: folder)
        draft.body = "Changed"
        #expect(throws: (any Error).self) { try draft.save(in: folder) }
        #expect(try WorkspaceMemory.read(folder.appendingPathComponent("Preferences.md")) == "A reply")
        draft.filename = "../outside"
        #expect(!draft.canSave)
    }

    @Test func editPreservesAgentFormattingAndStaleWritesAreRejected() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try WorkspaceMemory.save("Original", to: file, replacing: "")
        let entry = try #require(WorkspaceMemory.list(folder).first)
        var draft = MemoryDraft(file: entry.url, original: "Original")
        #expect(!draft.edited && !draft.canSave)
        draft.body = "  Notes\n\n"
        #expect(throws: WorkspaceMemory.Failure.unavailable) { try draft.save(in: folder.appendingPathComponent("another")) }
        try draft.save(in: folder)
        #expect(try WorkspaceMemory.read(file) == draft.body)
        #expect(throws: WorkspaceMemory.Failure.changedOnDisk) { try draft.save(in: folder) }
    }
}
