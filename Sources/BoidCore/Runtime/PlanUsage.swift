import Foundation

/// Provider quota windows are independent of token counts and per-turn API costs.
public struct PlanUsage: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        public let minutes: Int
        public let group: String?
        public let used: Double
        public let reset: Date?

        public init(minutes: Int, group: String? = nil, used: Double, reset: Date?) {
            self.minutes = minutes
            self.group = group
            self.used = used
            self.reset = reset
        }

        public var remaining: Double { max(0, 100 - used) }

        public func isCurrent(at date: Date) -> Bool {
            reset.map { $0 > date } ?? true
        }
    }

    public let plan: String?
    public let windows: [Window]
    public let updated: Date

    public init(plan: String?, windows: [Window], updated: Date = Date()) {
        self.plan = plan
        self.windows = windows
        self.updated = updated
    }

    /// A summary across model groups uses the tightest limit for each period.
    /// It never sums limits or labels the primary window as five hours by position.
    public func summary(at date: Date) -> [Window] {
        let active = windows.filter { $0.isCurrent(at: date) }
        return Dictionary(grouping: active, by: \.minutes).values.compactMap { group in
            group.first { $0.group == nil } ?? group.max { $0.used < $1.used }
        }.sorted { $0.minutes < $1.minutes }
    }

    public static func parse(_ data: Data, agent: AgentKind, at date: Date = Date()) -> PlanUsage? {
        typealias Object = [String: Any]
        guard let json = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
        var windows: [Window] = []
        var plan: String?
        func add(_ minutes: Int, _ percent: Double?, _ timestamp: Any?, group: String? = nil) {
            guard minutes > 0, let percent, percent.isFinite, (0...100).contains(percent) else { return }
            let reset: Date?
            if let seconds = timestamp as? Double {
                reset = Date(timeIntervalSince1970: seconds)
            } else if let iso = timestamp as? String {
                let parser = ISO8601DateFormatter()
                parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                reset = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
            } else {
                reset = nil
            }
            guard timestamp == nil || timestamp is NSNull || reset != nil else { return }
            let window = Window(minutes: minutes, group: group, used: percent, reset: reset)
            if window.isCurrent(at: date) { windows.append(window) }
        }
        switch agent {
        case .claudeCode:
            guard let reply = json["response"] as? Object, reply["request_id"] as? String == "usage",
                  reply["subtype"] as? String == "success", let body = reply["response"] as? Object,
                  let limits = body["rate_limits"] as? Object else { return nil }
            plan = body["subscription_type"] as? String
            for (key, minutes, group) in [("five_hour", 300, nil as String?), ("seven_day", 10080, nil),
                                          ("seven_day_opus", 10080, "Opus"), ("seven_day_sonnet", 10080, "Sonnet")] {
                guard let row = limits[key] as? Object else { continue }
                add(minutes, row["utilization"] as? Double, row["resets_at"], group: group)
            }
            for row in limits["limits"] as? [Object] ?? [] {
                let minutes: Int
                switch row["kind"] as? String {
                case "session": minutes = 300
                case "weekly_all": minutes = 10080
                default: continue
                }
                if !windows.contains(where: { $0.minutes == minutes && $0.group == nil }) {
                    add(minutes, row["percent"] as? Double, row["resets_at"])
                }
            }
        case .codex:
            guard json["id"] as? Int == 2, let result = json["result"] as? Object else { return nil }
            let groups = result["rateLimitsByLimitId"] as? [String: Object]
            guard let limits = groups?["codex"] ?? result["rateLimits"] as? Object else { return nil }
            plan = limits["planType"] as? String
            for key in ["primary", "secondary"] {
                guard let row = limits[key] as? Object, let minutes = row["windowDurationMins"] as? Int else { continue }
                add(minutes, row["usedPercent"] as? Double, row["resetsAt"])
            }
        case .antigravity:
            guard json["status"] as? String == "SUCCESS",
                  let command = json["command"] as? Object, let payload = command["data"] as? Object,
                  let groups = payload["groups"] as? [Object] else { return nil }
            for group in groups {
                for row in group["buckets"] as? [Object] ?? [] {
                    guard let fraction = row["remaining_fraction"] as? Double, (0...1).contains(fraction) else { continue }
                    let minutes: Int
                    switch row["window"] as? String {
                    case "5h": minutes = 300
                    case "weekly": minutes = 10080
                    case "daily": minutes = 1440
                    default: continue
                    }
                    add(minutes, (1 - fraction) * 100, row["reset_time"], group: group["name"] as? String)
                }
            }
        }
        guard !windows.isEmpty else { return nil }
        return PlanUsage(plan: plan, windows: windows, updated: date)
    }
}
