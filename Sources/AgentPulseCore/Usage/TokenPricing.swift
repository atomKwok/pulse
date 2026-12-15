import Foundation

/// Standard USD per million tokens, checked 2026-12-14.
/// https://platform.claude.com/docs/en/about-claude/pricing
/// https://developers.openai.com/api/docs/pricing/
/// Apply thresholds to individual requests before aggregating periods.
struct TokenPricing {
    let input: Double
    let output: Double
    let read: Double
    let write: Double
    let longWrite: Double

    private init(_ input: Double, _ output: Double, _ read: Double, _ write: Double, _ longWrite: Double) {
        self.input = input
        self.output = output
        self.read = read
        self.write = write
        self.longWrite = longWrite
    }

    static func rates(for model: String, prompt: Int) -> Self? {
        let id = model.lowercased().split(separator: "[").first.map(String.init) ?? ""
        switch id {
        case "claude-fable-5-2", "claude-mythos-5-2": return Self(8, 40, 0.20, 10, 16)
        case "claude-fable-5-1", "claude-mythos-5-1": return Self(10, 50, 0.25, 12.5, 20)
        case "claude-fable-5", "claude-mythos-5": return Self(10, 50, 1, 12.5, 20)
        case "claude-opus-5-5": return Self(4, 20, 0.20, 5, 8)
        case "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5":
            return Self(5, 25, 0.50, 6.25, 10)
        case "claude-sonnet-5-5": return Self(2, 10, 0.10, 2.5, 4)
        case "claude-sonnet-5": return Self(2, 10, 0.20, 2.5, 4)
        case "claude-sonnet-4-6", "claude-sonnet-4-5": return Self(3, 15, 0.30, 3.75, 6)
        case "claude-haiku-5-5":
            return prompt > 100_000 ? Self(0.50, 2.50, 0.05, 0.625, 1) : Self(0.10, 0.50, 0.01, 0.125, 0.20)
        default: break
        }

        let base: Self
        switch id {
        case "gpt-6.3-astra", "gpt-6.2-astra": base = Self(8, 40, 0.40, 10, 20)
        case "gpt-6.2-sol": base = Self(2, 10, 0.10, 2.5, 5)
        case "gpt-6.1-terra": base = Self(1, 5, 0.05, 1.25, 2.5)
        case "gpt-6-luna": base = Self(0.10, 0.50, 0.01, 0.125, 0.25)
        case "gpt-6-astra": base = Self(10, 50, 1, 12.5, 25)
        default: return nil
        }
        guard prompt > 272_000 else { return base }
        return Self(base.input * 2, base.output * 1.5, base.read * 2, base.write * 2, base.longWrite * 2)
    }
}

extension LocalTokenUsage {
    /// Store integer billionths of a dollar to keep sums stable across file order.
    func priced(model: String?, longWrites: Int = 0) -> Self {
        guard let model, let rate = TokenPricing.rates(for: model, prompt: total - output) else { return self }
        var result = self
        let long = min(cacheWrite, max(0, longWrites))
        let inputCost = Double(input) * rate.input + Double(cacheRead) * rate.read
        let writeCost = Double(cacheWrite - long) * rate.write + Double(long) * rate.longWrite
        result.nanoUSD = Int64(((inputCost + writeCost + Double(output) * rate.output) * 1000).rounded())
        result.pricedTokens = total
        return result
    }

    var apiValue: Double? {
        guard total == 0 || pricedTokens > 0 else { return nil }
        return Double(nanoUSD) / 1_000_000_000
    }
}
