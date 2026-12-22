import Foundation

/// Versioned schema migrations, tracked with `PRAGMA user_version`.
///
/// Runtime state lives here; memory, task specs and results are plain files.
public enum Schema {
    public static let migrations: [String] = [
        // v1
        """
        CREATE TABLE goals (
            id          TEXT PRIMARY KEY,
            title       TEXT NOT NULL,
            status      TEXT NOT NULL DEFAULT 'active',
            created_at  REAL NOT NULL,
            updated_at  REAL NOT NULL
        );

        CREATE TABLE accounts (
            id              TEXT PRIMARY KEY,
            agent           TEXT NOT NULL,
            name            TEXT NOT NULL,
            config_dir      TEXT NOT NULL,
            state           TEXT NOT NULL DEFAULT 'available',
            cooldown_until  REAL,
            priority        INTEGER NOT NULL DEFAULT 0,
            created_at      REAL NOT NULL
        );

        CREATE TABLE sessions (
            id           TEXT PRIMARY KEY,
            goal_id      TEXT REFERENCES goals(id) ON DELETE SET NULL,
            title        TEXT NOT NULL,
            agent        TEXT NOT NULL,
            model        TEXT,
            account_id   TEXT REFERENCES accounts(id) ON DELETE SET NULL,
            status       TEXT NOT NULL,
            summary      TEXT NOT NULL DEFAULT '',
            workdir      TEXT NOT NULL,
            external_id  TEXT,
            spec_path    TEXT,
            result_path  TEXT,
            attempts     INTEGER NOT NULL DEFAULT 0,
            created_at   REAL NOT NULL,
            updated_at   REAL NOT NULL
        );
        CREATE INDEX sessions_by_goal ON sessions(goal_id);
        CREATE INDEX sessions_by_status ON sessions(status);

        CREATE TABLE session_events (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id  TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            kind        TEXT NOT NULL,
            payload     TEXT NOT NULL,
            created_at  REAL NOT NULL
        );
        CREATE INDEX session_events_by_session ON session_events(session_id, id);

        CREATE TABLE messages (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            sender      TEXT NOT NULL,
            recipient   TEXT NOT NULL,
            kind        TEXT NOT NULL,
            body        TEXT NOT NULL,
            session_id  TEXT REFERENCES sessions(id) ON DELETE SET NULL,
            created_at  REAL NOT NULL,
            read_at     REAL
        );
        CREATE INDEX messages_inbox ON messages(recipient, read_at);
        """,
        // v2: projects own sessions; sessions carry effort, permission and who started them; bots.
        """
        CREATE TABLE projects (
            id                  TEXT PRIMARY KEY,
            name                TEXT NOT NULL,
            path                TEXT NOT NULL UNIQUE,
            default_agent       TEXT NOT NULL DEFAULT 'claude',
            default_model       TEXT,
            default_effort      TEXT,
            default_permission  TEXT NOT NULL DEFAULT 'edit',
            default_isolation   TEXT NOT NULL DEFAULT 'folder',
            created_at          REAL NOT NULL
        );

        CREATE TABLE bots (
            id           TEXT PRIMARY KEY,
            name         TEXT NOT NULL,
            agent        TEXT NOT NULL DEFAULT 'claude',
            model        TEXT,
            proactivity  TEXT NOT NULL DEFAULT 'suggest',
            always_on    INTEGER NOT NULL DEFAULT 1,
            project_ids  TEXT NOT NULL DEFAULT '',
            soul         TEXT NOT NULL DEFAULT '',
            session_id   TEXT REFERENCES sessions(id) ON DELETE SET NULL,
            created_at   REAL NOT NULL
        );

        ALTER TABLE sessions ADD COLUMN project_id TEXT REFERENCES projects(id) ON DELETE SET NULL;
        ALTER TABLE sessions ADD COLUMN effort TEXT;
        ALTER TABLE sessions ADD COLUMN permission TEXT NOT NULL DEFAULT 'edit';
        ALTER TABLE sessions ADD COLUMN started_by TEXT NOT NULL DEFAULT 'you';
        ALTER TABLE sessions ADD COLUMN branch TEXT;
        ALTER TABLE sessions ADD COLUMN kind TEXT NOT NULL DEFAULT 'work';
        ALTER TABLE sessions ADD COLUMN pending_prompt TEXT;
        CREATE INDEX sessions_by_project ON sessions(project_id);
        """,
        // v3: a bot can choose reasoning effort independently from its workers.
        "ALTER TABLE bots ADD COLUMN effort TEXT;",
        // v4: pending follow-ups are not part of the conversation until dispatched.
        """
        CREATE TABLE queued_inputs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            body TEXT NOT NULL
        );
        CREATE INDEX queued_inputs_by_session ON queued_inputs(session_id, id);
        """,
        // v5: retain profile identity for existing sessions even after removal.
        """
        ALTER TABLE accounts ADD COLUMN removed INTEGER NOT NULL DEFAULT 0;
        CREATE TABLE account_failover (agent TEXT PRIMARY KEY);
        """,
        // v6: restart recovery applies only to work owned by a previous host.
        """
        CREATE TABLE IF NOT EXISTS runtime_owners (
            session_id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
            runtime_id TEXT NOT NULL
        );
        """,
        // v7: keep the delivery choice out of the prompt and provider history.
        "ALTER TABLE messages ADD COLUMN delivery TEXT;",
    ]

    public static var currentVersion: Int { migrations.count }

    public static func migrate(_ db: Database) throws {
        let version = db.userVersion
        guard version < migrations.count else { return }
        for index in version..<migrations.count {
            try db.transaction {
                // The app and its host can open the same database concurrently.
                guard db.userVersion == index else { return }
                try db.execute(migrations[index])
                try db.setUserVersion(index + 1)
            }
        }
    }
}
