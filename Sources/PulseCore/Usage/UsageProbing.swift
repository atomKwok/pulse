import Foundation

protocol UsageProbing: Sendable {
    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot
}

/// Read independently so either source can update the UI while the other is busy.
protocol HistoryProviding: Sendable {
    func fetchHistory() async -> TokenHistory?
}

enum PlanIssue: String, Sendable {
    case missing = "Client executable not found"
    case unsupported = "Client does not support usage checks"
    case signedOut = "Sign-in required"
    case timedOut = "Account check timed out"
    case limited = "Rate limit reached"
    case failed = "Client request failed"
    case noLimits = "Client returned no plan limits"
    case invalid = "Unrecognized usage response"
}

/// Diagnostics must never copy full client output, paths or user agent strings.
struct ClientVersion: Equatable, Sendable {
    let value: String

    init?(_ text: String?) {
        guard let text, let range = text.range(of: #"(?<![0-9.])[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,6}(?![0-9.])"#,
                                               options: .regularExpression) else { return nil }
        value = String(text[range])
    }
}
