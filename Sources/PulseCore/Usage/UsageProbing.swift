import Foundation

protocol UsageProbing: Sendable {
    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot
}

/// A long first history scan can finish after the account check.
protocol PlanReportingProbe: UsageProbing {
    func fetch(trigger: RefreshTrigger, reportPlan: @Sendable (AgentUsageSnapshot) async -> Void) async -> AgentUsageSnapshot
}

extension PlanReportingProbe {
    func fetch(trigger: RefreshTrigger = .automatic) async -> AgentUsageSnapshot {
        await fetch(trigger: trigger) { _ in }
    }
}

extension CodexUsageProbe: PlanReportingProbe {}

extension ClaudeUsageProbe: UsageProbing {}
