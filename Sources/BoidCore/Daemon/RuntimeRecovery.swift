import Foundation

extension BoidStore {
    /// Only the exclusive daemon owner calls this. Old GUI and standalone CLI
    /// sessions may share this DB, so never sweep every row marked running.
    func installRuntime(id: String) throws {
        try db.transaction {
            try db.run("""
                UPDATE sessions SET status = 'failed', summary = ?, updated_at = ?
                WHERE status IN ('pending','running','waiting_human') AND pending_prompt IS NULL AND id IN
                    (SELECT session_id FROM runtime_owners WHERE runtime_id <> ?)
                """, [.text("Background service stopped. Check changes before continuing."), .date(Date()), .text(id)])
            try db.run("DELETE FROM runtime_owners WHERE runtime_id <> ?", [.text(id)])
        }
        runtimeID = id
    }

    func recordRuntimeOwner(_ id: String) throws {
        guard let runtimeID else { return }
        try db.run("INSERT OR REPLACE INTO runtime_owners (session_id, runtime_id) VALUES (?, ?)",
                   [.text(id), .text(runtimeID)])
    }
}
