import Foundation

/// A quote in USD for token usage. Keep all digits until the view formats the total.
public struct APIQuote: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var tokens: Int
        public var dollars: Decimal?

        init(_ count: Int, rate: Decimal?) {
            tokens = count
            dollars = rate.map { Decimal(count) * $0 / 1_000_000 }
        }

        static func + (lhs: Self, rhs: Self) -> Self {
            var result = Self(lhs.tokens + rhs.tokens, rate: nil)
            if let a = lhs.dollars, let b = rhs.dollars { result.dollars = a + b }
            return result
        }
    }

    public var input: Line
    public var reads: Line
    public var writes: Line
    public var output: Line
    public var inputWithReads: Line { input + reads }
    public var inputTokens: Int { input.tokens + reads.tokens + writes.tokens }
    public var dollars: Decimal?
    public var standardDollars: Decimal?
    public var models: Set<String>
    public var tiers: Set<String>
    public var cacheKnown: Bool
    public var reported: Bool
    public var estimated: Bool

    static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        sum.input = lhs.input + rhs.input
        sum.reads = lhs.reads + rhs.reads
        sum.writes = lhs.writes + rhs.writes
        sum.output = lhs.output + rhs.output
        sum.models.formUnion(rhs.models)
        sum.tiers.formUnion(rhs.tiers)
        sum.cacheKnown = lhs.cacheKnown && rhs.cacheKnown
        sum.reported = lhs.reported || rhs.reported
        sum.estimated = lhs.estimated || rhs.estimated
        // A partial price is misleading when one of the requests has no rate.
        sum.dollars = lhs.dollars.flatMap { a in rhs.dollars.map { a + $0 } }
        sum.standardDollars = lhs.standardDollars.flatMap { a in rhs.standardDollars.map { a + $0 } }
        return sum
    }

    static func price(_ usage: TokenUsage, model: String?, date: Date, estimated: Bool = false) -> Self? {
        guard let total = usage.inputTokens, let out = usage.outputTokens, total >= 0, out >= 0 else { return nil }
        let read = usage.cachedInputTokens ?? 0
        let write = usage.cacheWriteInputTokens ?? 0
        let long = usage.longCacheWriteTokens ?? 0
        guard (0...total).contains(read), (0...(total - read)).contains(write),
              (0...write).contains(long) else { return nil }

        let id = model.map(Rate.canonical)
        let reported = usage.costUSD.flatMap { $0.isFinite && $0 >= 0 ? Decimal(string: String($0)) : nil }
        let tier = Rate.tier(usage.serviceTier)
        let rate = id.flatMap { Rate.lookup($0, input: total, tier: tier, date: date) }
        let input = Line(total - read - write, rate: rate?.input)
        let reads = Line(read, rate: rate?.read)
        let writes = Line(write - long, rate: rate?.write) + Line(long, rate: rate?.longWrite)
        let output = Line(out, rate: rate?.output)
        let calculated = (input + reads + writes + output).dollars
        // A session can mix tiers, so undo the multiplier per request.
        let standard = rate.flatMap { price in calculated.map { $0 / price.multiplier } }
        let uncertainCache = usage.cachedInputTokens == nil || (write > 0 && usage.longCacheWriteTokens == nil)
        return Self(input: input, reads: reads, writes: writes, output: output,
                    dollars: reported ?? calculated, standardDollars: reported == nil ? standard : nil,
                    models: Set([id].compactMap { $0 }),
                    tiers: id?.hasPrefix("gpt-") == true ? [tier] : [],
                    cacheKnown: usage.cachedInputTokens != nil,
                    reported: reported != nil, estimated: reported == nil && (estimated || uncertainCache))
    }
}

// Public USD prices per million text tokens, verified 2026-12-15. Match only
// known IDs. Never substitute a cheaper sibling for a missing model.
private struct Rate {
    var input: Decimal
    var read: Decimal
    var output: Decimal
    var write: Decimal
    var longWrite: Decimal
    var multiplier: Decimal

    static func canonical(_ model: String) -> String {
        var id = model.lowercased()
        if id.hasPrefix("openai/") { id.removeFirst(7) }
        if id.hasPrefix("gemini-") || id.hasPrefix("claude-") {
            for suffix in ["-low", "-medium", "-high", "-xhigh"] where id.hasSuffix(suffix) {
                id.removeLast(suffix.count)
                break
            }
        }
        return id.replacingOccurrences(of: #"-[0-9]{4}-?[0-9]{2}-?[0-9]{2}$"#, with: "", options: .regularExpression)
    }

    static func tier(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "priority", "fast": "Fast"
        case "ultrafast": "Ultrafast"
        case "flex": "Flex"
        case "default", "standard", "auto", nil: "Standard"
        default: "Unknown"
        }
    }

    static func lookup(_ model: String, input: Int, tier: String, date: Date) -> Self? {
        // https://developers.openai.com/api/docs/pricing
        // https://platform.claude.com/docs/en/about-claude/pricing
        // https://aistudio.google.com/docs/pricing
        let prices: (Decimal, Decimal, Decimal)
        switch model {
        case "gpt-6.3-astra", "gpt-6.2-astra": prices = (8, 0.4, 40)
        case "gpt-6.2-sol", "gpt-6.1-sol": prices = (2, 0.1, 10)
        case "gpt-6.1-terra": prices = (1, 0.05, 5)
        case "gpt-6-astra": prices = (10, 1, 50)
        case "gpt-6-sol": prices = (2, 0.2, 10)
        case "gpt-6-luna": prices = (0.1, 0.01, 0.5)
        case "gpt-5.6-sol": prices = (5, 0.5, 30)
        case "gpt-5.6-terra": prices = (2, 0.2, 12)
        case "gpt-5.6-luna", "gpt-reserve": prices = (0.2, 0.02, 1.2)
        case "gpt-5.5": prices = (5, 0.5, 30)
        case "gpt-5.4": prices = (2.5, 0.25, 15)
        case "claude-opus-5-5": prices = (4, 0.2, 20)
        case "claude-sonnet-5-5": prices = (2, 0.1, 10)
        case "claude-haiku-5-5": prices = input > 100_000 ? (0.5, 0.05, 2.5) : (0.1, 0.01, 0.5)
        case "claude-mythos-5-2": prices = (8, 0.2, 40)
        case "claude-fable-5-1", "claude-mythos-5-1": prices = (10, 0.25, 50)
        case "claude-fable-5", "claude-mythos-5": prices = (10, 1, 50)
        case "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5":
            prices = (5, 0.5, 25)
        case "claude-sonnet-5": prices = (2, 0.2, 10)
        case "claude-sonnet-4-6", "claude-sonnet-4-5": prices = (3, 0.3, 15)
        case "claude-haiku-4-5": prices = (1, 0.1, 5)
        case "gemini-4-neon": prices = (3, 0.15, 15)
        case "gemini-4-carbon", "gemini-4-argon": prices = (4, 0.2, 20)
        case "gemini-4-hydrogen": prices = (1.5, 0.075, 7.5)
        default: return nil
        }
        var (base, read, output) = prices
        var scale: Decimal = 1
        if model.hasPrefix("gpt-") {
            // Apply the long-context premium per API request, never per thread.
            if input > 272_000 {
                base *= 2
                read *= 2
                output *= 1.5
            }
            switch tier {
            case "Standard": scale = 1
            case "Fast": scale = model == "gpt-5.5" ? 2.5 : 2
            case "Flex": scale = 0.5
            case "Ultrafast":
                switch model {
                case "gpt-6.2-astra", "gpt-6.2-sol":
                    // 2027-03-01 00:00 Pacific, end of promotional pricing.
                    scale = date.timeIntervalSince1970 < 1_803_888_000 ? 3 : 6
                case "gpt-6.1-sol": scale = 6
                default: return nil
                }
            default: return nil
            }
            base *= scale
            read *= scale
            output *= scale
        }
        let legacy = model == "gpt-5.4" || model == "gpt-5.5"
        let short: Decimal = legacy ? 1 : 1.25
        let long: Decimal = legacy ? 1 : model.hasPrefix("claude-") ? 2 : 2.5
        return Self(input: base, read: read, output: output, write: base * short, longWrite: base * long,
                    multiplier: scale)
    }
}
