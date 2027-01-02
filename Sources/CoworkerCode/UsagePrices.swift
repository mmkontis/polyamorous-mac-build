import Foundation

// What a request would cost at the API's list prices, and what a subscription costs. Read from the providers' own pages on
// 27 Dec 2026: platform.claude.com/docs/en/about-claude/pricing and developers.openai.com/api/docs/pricing. When a price
// changes, change it here and raise `version`: the ledger works every request out again from its tokens.

/// Dollars for a million tokens.
struct TokenPrice: Equatable {
    var input: Double, write5m: Double, write1h: Double, read: Double, output: Double

    /// Anthropic's: writing to the cache costs 1.25 times the input for five minutes and twice for an hour.
    static func claude(_ input: Double, _ output: Double, read: Double) -> TokenPrice {
        TokenPrice(input: input, write5m: input * 1.25, write1h: input * 2, read: read, output: output)
    }
    /// OpenAI's: the same for 30 minutes and for 12 hours, where the model has it.
    static func openAI(_ input: Double, _ read: Double, _ output: Double) -> TokenPrice {
        TokenPrice(input: input, write5m: input * 1.25, write1h: input * 2, read: read, output: output)
    }
    func times(_ k: Double, output o: Double? = nil) -> TokenPrice {
        TokenPrice(input: input * k, write5m: write5m * k, write1h: write1h * k, read: read * k, output: output * (o ?? k))
    }
}

struct TokenCount: Equatable {
    var input = 0, write5m = 0, write1h = 0, read = 0, output = 0, searches = 0
    /// All that was sent, also what came from the cache: it decides the price of a long prompt.
    var prompt: Int { input + write5m + write1h + read }
    var all: Int { prompt + output }
}

enum UsagePrices {
    static let version = 1
    static let read = "27 Dec 2026"
    static let search = 10.0 / 1000

    /// "claude-haiku-4-5-20251001" and "claude-opus-4-8[1m]" are priced by their name alone.
    static func plain(_ model: String) -> String {
        var m = model
        if let b = m.firstIndex(of: "[") { m = String(m[..<b]) }
        if let r = m.range(of: #"-20\d{6}$"#, options: .regularExpression) { m = String(m[..<r.lowerBound]) }
        return m
    }

    private static let claude: [String: TokenPrice] = [
        "claude-fable-5-2": .claude(8, 40, read: 0.20), "claude-mythos-5-2": .claude(8, 40, read: 0.20),
        "claude-fable-5-1": .claude(10, 50, read: 0.25), "claude-mythos-5-1": .claude(10, 50, read: 0.25),
        "claude-fable-5": .claude(10, 50, read: 1), "claude-mythos-5": .claude(10, 50, read: 1),
        "claude-opus-5-6": .claude(4, 20, read: 0.20), "claude-opus-5-5": .claude(4, 20, read: 0.20),
        "claude-opus-5": .claude(5, 25, read: 0.50), "claude-opus-4-8": .claude(5, 25, read: 0.50),
        "claude-opus-4-7": .claude(5, 25, read: 0.50), "claude-opus-4-6": .claude(5, 25, read: 0.50),
        "claude-opus-4-5": .claude(5, 25, read: 0.50), "claude-opus-4-1": .claude(15, 75, read: 1.50),
        "claude-opus-4": .claude(15, 75, read: 1.50),
        "claude-sonnet-5-6": .claude(2, 10, read: 0.10), "claude-sonnet-5-5": .claude(2, 10, read: 0.10),
        "claude-sonnet-5": .claude(2, 10, read: 0.20), "claude-sonnet-4-6": .claude(3, 15, read: 0.30),
        "claude-sonnet-4-5": .claude(3, 15, read: 0.30), "claude-sonnet-4": .claude(3, 15, read: 0.30),
        "claude-haiku-5-5": .claude(0.10, 0.50, read: 0.01), "claude-haiku-4-5": .claude(1, 5, read: 0.10),
    ]
    private static let openAI: [String: TokenPrice] = [
        "gpt-6.3-astra": .openAI(8, 0.40, 40), "gpt-6.2-astra": .openAI(8, 0.40, 40), "gpt-6-astra": .openAI(10, 1, 50),
        "gpt-6.2-sol": .openAI(2, 0.10, 10), "gpt-6.1-sol": .openAI(2, 0.10, 10), "gpt-6-sol": .openAI(2, 0.20, 10),
        "gpt-6.1-terra": .openAI(1, 0.05, 5), "gpt-6-luna": .openAI(0.10, 0.01, 0.50),
        "gpt-5.6-sol": .openAI(5, 0.50, 30), "gpt-5.6-terra": .openAI(2, 0.20, 12), "gpt-5.6-luna": .openAI(0.20, 0.02, 1.20),
        "gpt-5.5": .openAI(5, 0.50, 30), "gpt-5.4": .openAI(2.50, 0.25, 15), "gpt-5.4-mini": .openAI(0.75, 0.075, 4.50),
        "gpt-5.4-nano": .openAI(0.20, 0.02, 1.25), "gpt-5.3-codex": .openAI(1.75, 0.175, 14), "gpt-5.2": .openAI(1.75, 0.175, 14),
        "gpt-5.1": .openAI(1.25, 0.125, 10),
    ]
    /// OpenAI's prices for a request over 272,000 tokens: twice, and one and a half times for what is written.
    private static let long: Set<String> = ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6-astra", "gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-sol", "gpt-6.1-terra",
                                            "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-5.5", "gpt-5.4"]

    /// Nil for a model without a list price: its tokens are counted, and said to have no price.
    static func price(_ model: String, prompt: Int, fast: Bool = false, us: Bool = false) -> TokenPrice? {
        let m = plain(model)
        if var p = claude[m] {
            // Haiku 5.5 alone is priced by the length of the prompt.
            if m == "claude-haiku-5-5", prompt > 100_000 { p = p.times(5) }
            if fast { p = p.times(2) }
            return us ? p.times(1.1) : p
        }
        if var p = openAI[m] {
            if long.contains(m), prompt > 272_000 { p = p.times(2, output: 1.5) }
            return fast ? p.times(m == "gpt-5.5" ? 2.5 : 2) : p
        }
        return nil
    }

    static func dollars(_ model: String, _ n: TokenCount, fast: Bool = false, us: Bool = false) -> Double? {
        guard let p = price(model, prompt: n.prompt, fast: fast, us: us) else { return nil }
        return (Double(n.input) * p.input + Double(n.write5m) * p.write5m + Double(n.write1h) * p.write1h
                + Double(n.read) * p.read + Double(n.output) * p.output) / 1_000_000 + Double(n.searches) * search
    }

    // MARK: what a subscription costs

    /// Dollars a month at the list price, without tax, from the plan a reading names ("team · Max 5x", "Prolite"). A Team seat
    /// with the limits of Max 5x is a Premium seat: 100 a month when the year is paid at once, which is
    /// what counts here, and 125 month by month. Nil: you say it yourself.
    static func month(provider: String, plan: String?) -> Double? {
        let p = (plan ?? "").lowercased()
        switch provider {
        case "claude":
            if p.contains("team") { return p.contains("max") ? 100 : 25 }
            if p.contains("20x") { return 200 }
            if p.contains("5x") || p.contains("max") { return 100 }
            return p.contains("pro") ? 20 : nil
        case "codex":
            if p.contains("prolite") || p.contains("pro lite") { return 100 }
            if p.contains("business") || p.contains("team") { return 25 }
            if p.contains("plus") { return 20 }
            return p.contains("pro") ? 200 : nil
        default: return nil
        }
    }

    /// What the price field says below its number.
    static func words(provider: String, plan: String?) -> String {
        guard let m = month(provider: provider, plan: plan) else { return "This plan has no list price here." }
        let p = (plan ?? "").lowercased()
        if provider == "claude", p.contains("team"), p.contains("max") { return "$\(Int(m)) is the price when you pay for a year, $125 month by month. Leave it empty for $\(Int(m))." }
        return "The list price is $\(Int(m)), or less when you pay for a year. Leave it empty for that."
    }

    /// The part of a month's price that one weekly limit stands for.
    static let weeks = 365.25 / 12 / 7
    static func week(ofMonth m: Double) -> Double { m / weeks }
}
