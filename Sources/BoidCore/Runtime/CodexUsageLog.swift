import Foundation

/// Codex exec returns cumulative counters. The local rollout has the per-request
/// data needed for cache hits, model switches, Fast mode and long-context rates.
struct CodexUsageLog {
    struct Entry {
        let total: TokenUsage
        let request: TokenUsage
        let model: String?
        let estimated: Bool
    }

    var entries: [Entry] = []

    static func read(id: String, created: Date, home: URL) -> Self {
        rollout(id: id, created: created, home: home).map(parse) ?? Self()
    }

    static func home(configDir: String?) -> URL {
        (configDir ?? ShellEnvironment.current["CODEX_HOME"]).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    static func rollout(id: String, created: Date, home: URL) -> Data? {
        // Only open the exact thread under this account. A UUIDv7's first 48 bits
        // give the creation time even if Boid first saw the thread on a later day.
        guard let uuid = UUID(uuidString: id) else { return nil }
        let key = uuid.uuidString.lowercased()
        var day = created
        if key[key.index(key.startIndex, offsetBy: 14)] == "7",
           let ms = Int64(key.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) {
            day = Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "yyyy/MM/dd"
        for offset in [0, -1, 1] {
            let date = day.addingTimeInterval(Double(offset) * 86400)
            let folder = home.appendingPathComponent("sessions/" + dates.string(from: date))
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
                  let file = files.first(where: {
                      $0.lastPathComponent.hasPrefix("rollout-") && $0.lastPathComponent.hasSuffix("-\(key).jsonl")
                  }),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            return data
        }
        return nil
    }

    static func parse(_ data: Data) -> Self {
        typealias Object = [String: Any]
        var log = Self()
        var model: String?
        var tier: String?
        var retention: String?
        var previous: TokenUsage?
        // Skip message and tool records without decoding or retaining their bodies.
        let markers = ["\"token_count\"", "\"turn_context\"", "\"thread_settings_applied\""].map { Data($0.utf8) }
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data[offset...].firstIndex(of: 10) ?? data.endIndex
            let line = data[offset..<end]
            offset = end + 1
            guard markers.contains(where: { line.prefix(512).range(of: $0) != nil }),
                  let root = try? JSONSerialization.jsonObject(with: line) as? Object,
                  let payload = root["payload"] as? Object else { continue }
            if root["type"] as? String == "turn_context" {
                model = payload["model"] as? String ?? model
                tier = payload["service_tier"] as? String ?? tier
                continue
            }
            guard root["type"] as? String == "event_msg" else { continue }
            if payload["type"] as? String == "thread_settings_applied",
               let settings = payload["thread_settings"] as? Object {
                model = settings["model"] as? String ?? model
                if let value = settings["service_tier"] { tier = value as? String ?? "standard" }
                retention = settings["prompt_cache_retention"] as? String ?? retention
                continue
            }
            guard payload["type"] as? String == "token_count",
                  let info = payload["info"] as? Object,
                  let current = info["total_token_usage"] as? Object else { continue }
            let total = TokenUsage.codex(current)
            guard let delta = total.subtracting(previous), delta.inputTokens != 0 || delta.outputTokens != 0 else { continue }
            previous = total
            let last = (info["last_token_usage"] as? Object).map(TokenUsage.codex)
            let matches = last?.inputTokens == delta.inputTokens && last?.outputTokens == delta.outputTokens
            var request = matches ? (last ?? delta) : delta
            request.cachedInputTokens = request.cachedInputTokens ?? delta.cachedInputTokens
            request.cacheWriteInputTokens = request.cacheWriteInputTokens ?? delta.cacheWriteInputTokens
            if retention == "12h" { request.longCacheWriteTokens = request.cacheWriteInputTokens }
            if retention == "30m" { request.longCacheWriteTokens = 0 }
            request.serviceTier = request.serviceTier ?? info["service_tier"] as? String ?? tier
            log.entries.append(Entry(total: total, request: request, model: info["model"] as? String ?? model,
                                     estimated: !matches))
        }
        return log
    }
}

extension TokenUsage {
    /// A missing prior cache count is unknown, not zero.
    func subtracting(_ previous: TokenUsage?) -> Self? {
        guard let inputTokens, let outputTokens, inputTokens >= 0, outputTokens >= 0 else { return nil }
        guard let previous else { return self }
        guard let i = previous.inputTokens, let o = previous.outputTokens,
              inputTokens >= i, outputTokens >= o else { return nil }
        func delta(_ a: Int?, _ b: Int?) -> Int? {
            guard let a, let b, a >= b, b >= 0 else { return nil }
            return a - b
        }
        return Self(inputTokens: inputTokens - i, outputTokens: outputTokens - o,
                    cachedInputTokens: delta(cachedInputTokens, previous.cachedInputTokens),
                    cacheWriteInputTokens: delta(cacheWriteInputTokens, previous.cacheWriteInputTokens),
                    longCacheWriteTokens: delta(longCacheWriteTokens, previous.longCacheWriteTokens),
                    reasoningOutputTokens: delta(reasoningOutputTokens, previous.reasoningOutputTokens),
                    serviceTier: serviceTier)
    }
}
