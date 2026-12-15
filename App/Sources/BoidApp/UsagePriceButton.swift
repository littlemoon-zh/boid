#if os(macOS)
import BoidCore
import SwiftUI

private func usd(_ amount: Decimal, compact: Bool = false) -> String {
    let maxDigits = compact && amount >= 0.0001 ? 4 : 10
    let style = Decimal.FormatStyle.number.locale(Locale(identifier: "en_US_POSIX"))
        .precision(.fractionLength(4...maxDigits))
    return "$" + amount.formatted(style)
}

struct UsagePriceButton: View {
    let report: SessionUsage
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                Text(verbatim: "API").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.muted)
                if let amount = report.total.dollars {
                    Text(verbatim: (report.total.estimated ? "≈" : "") + usd(amount, compact: true))
                        .fontWeight(.medium)
                } else {
                    Text(verbatim: "—")
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 5).frame(height: 22)
        }
        .buttonStyle(QuietButton(selected: showing))
        .help("API cost breakdown")
        .popover(isPresented: $showing, arrowEdge: .top) {
            PriceDetails(report: report)
                .font(.body).foregroundStyle(Theme.ink).lineLimit(nil)
        }
    }
}

struct PriceDetails: View {
    let report: SessionUsage
    @State private var last = false
    private var quote: APIQuote { last ? report.lastTurn : report.total }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if report.turns > 1 {
                Picker("API cost breakdown", selection: $last) {
                    Text("Session total").tag(false)
                    Text("Last turn").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if !quote.models.isEmpty {
                Text(verbatim: (quote.models.sorted() + quote.tiers.sorted()).joined(separator: "  ·  "))
                    .foregroundStyle(Theme.muted).font(.callout).lineLimit(2)
            }
            Grid(alignment: .trailing, horizontalSpacing: 15, verticalSpacing: 8) {
                GridRow {
                    Text("API equivalent").gridColumnAlignment(.leading)
                    Text("Tokens")
                    if !quote.reported { Text(verbatim: "USD") }
                }
                .font(.caption).foregroundStyle(Theme.muted)
                if quote.cacheKnown {
                    row("Uncached input", quote.input)
                    row("Cache reads", quote.reads)
                } else {
                    row("Input tokens", quote.inputWithReads)
                }
                if quote.writes.tokens > 0 { row("Cache writes", quote.writes) }
                row("Output", quote.output)
            }
            .frame(maxWidth: .infinity)
            .monospacedDigit()
            Hairline()
            HStack {
                Text(last ? "Last turn" : "Session total")
                Spacer()
                if let amount = quote.dollars {
                    Text(verbatim: (quote.estimated ? "≈" : "") + usd(amount))
                        .monospacedDigit().textSelection(.enabled)
                } else {
                    Text("Rate unavailable")
                }
            }
            .fontWeight(.semibold)
            if let standard = quote.standardDollars, let amount = quote.dollars, standard != amount {
                HStack {
                    Text("At Standard rates")
                    Spacer()
                    Text(verbatim: usd(standard)).monospacedDigit().textSelection(.enabled)
                }
                .foregroundStyle(Theme.muted).font(.callout).padding(.top, -7)
            }
            Group {
                if quote.dollars == nil {
                    Text("Missing usage or pricing data. No partial total is shown.")
                } else if quote.reported {
                    Text("The CLI reported this estimate. Subscription charges may differ.")
                } else if quote.estimated {
                    Text("Some usage details are missing. The price is approximate.")
                } else {
                    Text("Based on API token rates. Your subscription is billed separately.")
                }
            }
            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 348)
        .background(Theme.paper)
    }

    private func row(_ title: LocalizedStringKey, _ line: APIQuote.Line) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(line.tokens, format: .number)
            if !quote.reported { Text(verbatim: line.dollars.map { usd($0) } ?? "—") }
        }
    }
}
#endif
