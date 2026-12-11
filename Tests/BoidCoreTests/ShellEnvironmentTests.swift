import XCTest
@testable import BoidCore

final class ShellEnvironmentTests: XCTestCase {
    func testParsesOnlyWhatFollowsTheMarker() {
        let raw = "Welcome banner from .zshrc\n__BOID_ENV_BEGIN__PATH=/opt/homebrew/bin:/usr/bin\0HOME=/Users/me\0MULTI=a\nb\0_=/usr/bin/env\0SHLVL=2\0"
        let parsed = ShellEnvironment.parse(Data(raw.utf8))
        XCTAssertEqual(parsed, ["PATH": "/opt/homebrew/bin:/usr/bin", "HOME": "/Users/me", "MULTI": "a\nb"])
    }

    func testNoMarkerMeansNoEnvironment() {
        XCTAssertNil(ShellEnvironment.parse(Data("zsh: command not found".utf8)))
    }

    func testCapturesFromARealShell() throws {
        let parsed = try XCTUnwrap(ShellEnvironment.capture(shell: "/bin/sh"))
        XCTAssertNotNil(parsed["PATH"])
        XCTAssertNotNil(ShellEnvironment.current["PATH"])
    }
}
