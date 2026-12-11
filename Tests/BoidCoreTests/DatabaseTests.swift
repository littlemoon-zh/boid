import XCTest
@testable import BoidCore

final class DatabaseTests: XCTestCase {
    func testRoundTripsAllValueTypes() throws {
        let db = try Database(path: ":memory:")
        try db.execute("CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT)")
        try db.run("INSERT INTO t VALUES (?, ?, ?, ?, ?)",
                   [.integer(42), .real(1.5), .text("héllo ✓"), .blob([1, 2, 3]), .null])
        let row = try XCTUnwrap(db.query("SELECT * FROM t").first)
        XCTAssertEqual(row["i"], .integer(42))
        XCTAssertEqual(row["r"], .real(1.5))
        XCTAssertEqual(row["s"], .text("héllo ✓"))
        XCTAssertEqual(row["b"], .blob([1, 2, 3]))
        XCTAssertEqual(row["n"], .null)
        XCTAssertEqual(db.lastInsertRowID, 1)
    }

    func testTransactionRollsBackOnError() throws {
        let db = try Database(path: ":memory:")
        try db.execute("CREATE TABLE t (x INTEGER)")
        struct Boom: Error {}
        XCTAssertThrowsError(try db.transaction {
            try db.run("INSERT INTO t VALUES (1)")
            throw Boom()
        })
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM t").first?.int("n"), 0)
    }

    func testBadSQLThrows() throws {
        let db = try Database(path: ":memory:")
        XCTAssertThrowsError(try db.query("SELEKT 1"))
    }

    func testMigrationsAreIdempotent() throws {
        let path = try temporaryDirectory() + "/boid.sqlite"
        do {
            let db = try Database(path: path)
            try Schema.migrate(db)
            XCTAssertEqual(db.userVersion, Schema.currentVersion)
        }
        let reopened = try Database(path: path)
        try Schema.migrate(reopened)
        XCTAssertEqual(reopened.userVersion, Schema.currentVersion)
        let tables = try reopened.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            .compactMap { $0.string("name") }
        for table in ["accounts", "goals", "messages", "session_events", "sessions"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }
    }
}
