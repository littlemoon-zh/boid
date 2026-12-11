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
    ]

    public static var currentVersion: Int { migrations.count }

    public static func migrate(_ db: Database) throws {
        let version = db.userVersion
        guard version < migrations.count else { return }
        for index in version..<migrations.count {
            try db.transaction {
                try db.execute(migrations[index])
                try db.setUserVersion(index + 1)
            }
        }
    }
}
