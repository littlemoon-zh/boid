import XCTest
@testable import BoidCore

final class PlanUsageTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testWeeklyOnlyCodexWindowIsNotMislabelledAsFiveHours() throws {
        let data = Data(#"{"id":2,"result":{"rateLimits":{"planType":"pro","primary":{"windowDurationMins":10080,"usedPercent":19,"resetsAt":1800000010},"secondary":null}}}"#.utf8)
        let plan = try XCTUnwrap(PlanUsage.parse(data, agent: .codex, at: now))
        XCTAssertEqual(plan.plan, "pro")
        XCTAssertEqual(plan.summary(at: now).first?.minutes, 10080)
        XCTAssertEqual(plan.windows.first?.remaining, 81)
        XCTAssertTrue(plan.summary(at: now.addingTimeInterval(10)).isEmpty)
    }

    func testClaudeIgnoresMissingAndExpiredLimits() throws {
        let data = Data(#"""
        {"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{
          "subscription_type":"team","rate_limits":{
            "five_hour":{"utilization":0,"resets_at":"2027-12-15T12:59:59.552865+00:00"},
            "seven_day":{"utilization":94,"resets_at":"2025-12-15T12:59:59Z"},
            "seven_day_opus":{"utilization":null},
            "limits":[{"kind":"session","percent":0}]
          }}}}
        """#.utf8)
        let plan = try XCTUnwrap(PlanUsage.parse(data, agent: .claudeCode, at: now))
        XCTAssertEqual(plan.plan, "team")
        XCTAssertEqual(plan.windows.count, 1)
        XCTAssertNotNil(plan.windows[0].reset)
        XCTAssertEqual(plan.windows[0].remaining, 100)
    }

    func testAntigravityKeepsGroupsAndReportsTightestLimitPerWindow() throws {
        let data = Data(#"""
        {"status":"SUCCESS","command":{"data":{"groups":[
          {"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":0.3,"reset_time":"2027-12-15T13:30:00Z"},
            {"window":"5h","remaining_fraction":1}]},
          {"name":"Other","buckets":[{"window":"5h","remaining_fraction":0.25,"reset_time":null},
            {"window":"weekly","remaining_fraction":0.94}]}
        ]}}}
        """#.utf8)
        let plan = try XCTUnwrap(PlanUsage.parse(data, agent: .antigravity, at: now))
        XCTAssertEqual(plan.windows.count, 4)
        XCTAssertEqual(plan.summary(at: now).map(\.remaining), [25, 30])
        XCTAssertEqual(plan.summary(at: now).map(\.group), ["Other", "Gemini"])
        XCTAssertNil(plan.summary(at: now)[0].reset)
    }

    func testOverallLimitTakesPriorityOverModelSpecificWindow() {
        let usage = PlanUsage(plan: "team", windows: [
            .init(minutes: 10080, group: "Opus", used: 95, reset: nil),
            .init(minutes: 10080, used: 21, reset: nil)
        ])
        XCTAssertEqual(usage.summary(at: now).map(\.remaining), [79])
    }

    func testMalformedOrUnavailableQuotaDoesNotBecomeFullQuota() {
        let invalid = [
            #"{"id":2,"result":{"rateLimits":{"primary":{"windowDurationMins":300,"usedPercent":-3}}}}"#,
            #"{"status":"SUCCESS","command":{"data":{"groups":[{"buckets":[{"window":"5h","remaining_fraction":8}]}]}}}"#,
            #"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits":null}}}"#,
            #"{"error":"not logged in"}"#,
            "not JSON"
        ]
        for agent in AgentKind.allCases {
            for sample in invalid { XCTAssertNil(PlanUsage.parse(Data(sample.utf8), agent: agent)) }
        }
    }
}
