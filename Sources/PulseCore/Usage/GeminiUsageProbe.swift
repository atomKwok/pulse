import Foundation

/// Fetches Gemini account quota windows by invoking `agy usage --json`
/// (riding on Antigravity's existing sign-in without touching Keychain or
/// credentials) and scans local Gemini CLI session logs for token history.
struct GeminiUsageProbe: UsageProbing, HistoryProviding {
    typealias CommandRunner = @Sendable (String, [String], TimeInterval, URL) async throws -> String
    typealias InstallationFinder = @Sendable (String) -> [String]

    private static let usageTimeout: TimeInterval = 25
    private static let versionTimeout: TimeInterval = 5

    private let tokens = GeminiTokenReader()
    private let runCommand: CommandRunner
    private let findInstallations: InstallationFinder
    private let locationsProvider: @Sendable () -> SessionLocations

    init(
        runCommand: @escaping CommandRunner = { executable, arguments, timeout, directory in
            try await ProcessRunner.run(
                executable: executable,
                arguments: arguments,
                timeout: timeout,
                currentDirectory: directory
            )
        },
        findInstallations: @escaping InstallationFinder = { name in
            ProcessRunner.installations(name, directories: ProcessRunner.pathDirectories())
        },
        locationsProvider: @escaping @Sendable () -> SessionLocations = { SessionLocations() }
    ) {
        self.runCommand = runCommand
        self.findInstallations = findInstallations
        self.locationsProvider = locationsProvider
    }

    func fetchHistory() async -> TokenHistory? {
        let locations = locationsProvider()
        return await tokens.history(in: locations.gemini, antigravityRoots: locations.antigravityRoots)
    }

    func fetch(trigger: RefreshTrigger = .automatic) async -> AgentUsageSnapshot {
        let candidates = findInstallations("agy")
        guard let executable = candidates.first else {
            return missingClientSnapshot()
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let version = await probeVersion(executable: executable, home: home)

        let output: String
        do {
            output = try await runCommand(executable, ["usage", "--json"], Self.usageTimeout, home)
        } catch ProcessRunnerError.timedOut {
            var failed = AgentUsageSnapshot.failure(.gemini, message: "Account check timed out.")
            failed.clientVersion = version
            failed.issue = .timedOut
            return failed
        } catch let ProcessRunnerError.terminated(_, errorOutput) {
            return Self.classifiedFailure(from: errorOutput, clientVersion: version)
        } catch ProcessRunnerError.executableNotFound {
            return missingClientSnapshot()
        } catch {
            var failed = AgentUsageSnapshot.failure(.gemini, message: "Account usage unavailable")
            failed.clientVersion = version
            failed.issue = .failed
            return failed
        }

        return Self.parseUsageOutput(output, clientVersion: version)
    }

    private func missingClientSnapshot() -> AgentUsageSnapshot {
        let hasGeminiCLI = !findInstallations("gemini").isEmpty
            || FileManager.default.fileExists(atPath: locationsProvider().gemini.appendingPathComponent("tmp").path)
        if hasGeminiCLI {
            var snapshot = AgentUsageSnapshot.failure(.gemini, message: "Plan limits unavailable")
            snapshot.issue = .unsupported
            return snapshot
        }
        var snapshot = AgentUsageSnapshot.failure(.gemini, message: "agy is not installed or not on PATH.")
        snapshot.issue = .missing
        return snapshot
    }

    private func probeVersion(executable: String, home: URL) async -> ClientVersion? {
        guard let output = try? await runCommand(executable, ["--version"], Self.versionTimeout, home) else {
            return nil
        }
        return ClientVersion(output)
    }

    static func classifiedFailure(from output: String, clientVersion: ClientVersion? = nil) -> AgentUsageSnapshot {
        let lower = output.lowercased()
        let issue: PlanIssue
        let message: String
        if lower.contains("sign in") || lower.contains("log in") || lower.contains("logged in")
            || lower.contains("unauthenticated") || lower.contains("not authenticated") || lower.contains("auth") {
            issue = .signedOut
            message = "Sign in to Gemini to see plan limits."
        } else if lower.contains("429") || lower.contains("rate limit") || lower.contains("resource_exhausted") {
            issue = .limited
            message = "Rate limit reached"
        } else if lower.contains("unknown command") || lower.contains("unsupported") {
            issue = .unsupported
            message = "Plan limits unavailable"
        } else {
            issue = .failed
            message = "Account usage unavailable"
        }
        var snapshot = AgentUsageSnapshot.failure(.gemini, message: message)
        snapshot.clientVersion = clientVersion
        snapshot.issue = issue
        return snapshot
    }

    static func parseUsageOutput(_ output: String, clientVersion: ClientVersion? = nil) -> AgentUsageSnapshot {
        guard let data = extractJSONObject(from: output),
              let envelope = try? JSONDecoder().decode(AgyUsageEnvelope.self, from: data) else {
            var failed = AgentUsageSnapshot.failure(.gemini, message: "Account usage unavailable")
            failed.clientVersion = clientVersion
            failed.issue = .invalid
            return failed
        }

        if let status = envelope.status?.uppercased(), !status.isEmpty, status != "SUCCESS", status != "OK" {
            let reason = [envelope.error, envelope.status].compactMap { $0 }.joined(separator: " ")
            return classifiedFailure(from: reason, clientVersion: clientVersion)
        }

        let groups = envelope.command?.data?.groups ?? []
        guard !groups.isEmpty else {
            var failed = AgentUsageSnapshot.failure(.gemini, message: "No usage limits reported")
            failed.clientVersion = clientVersion
            failed.issue = .noLimits
            return failed
        }

        let primaryIndex = groups.firstIndex(where: isPrimaryGroup) ?? 0
        var fiveHour = UsageWindow.placeholder(.fiveHour, message: "No usage limits reported")
        var weekly = UsageWindow.placeholder(.weekly, message: "No weekly limit returned.")
        var additional: [UsageWindow] = []

        for (index, group) in groups.enumerated() {
            let buckets = orderedBuckets(group.buckets ?? [])
            if index == primaryIndex {
                for bucket in buckets {
                    guard let used = usedPercentage(from: bucket.remainingFraction) else { continue }
                    let resetsAt = UsageTimestamp.parseISODate(bucket.resetTime)
                    if isFiveHour(bucket), fiveHour.usedPercentage == nil {
                        fiveHour = UsageWindow(kind: .fiveHour, usedPercentage: used, resetsAt: resetsAt, message: nil)
                    } else if isWeekly(bucket), weekly.usedPercentage == nil {
                        weekly = UsageWindow(kind: .weekly, usedPercentage: used, resetsAt: resetsAt, message: nil)
                    } else {
                        let label = bucket.name ?? bucket.id ?? bucket.window
                        additional.append(UsageWindow(
                            kind: isWeekly(bucket) ? .weekly : .fiveHour,
                            usedPercentage: used,
                            resetsAt: resetsAt,
                            message: nil,
                            label: label
                        ))
                    }
                }
            } else {
                let groupName = group.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                for bucket in buckets {
                    guard let used = usedPercentage(from: bucket.remainingFraction) else { continue }
                    let resetsAt = UsageTimestamp.parseISODate(bucket.resetTime)
                    let kind: UsageWindowKind = isWeekly(bucket) ? .weekly : .fiveHour
                    let windowLabel: String
                    if isFiveHour(bucket) {
                        windowLabel = "5h"
                    } else if isWeekly(bucket) {
                        windowLabel = "Week"
                    } else {
                        windowLabel = bucket.window ?? bucket.name ?? bucket.id ?? ""
                    }
                    let label = [groupName, windowLabel]
                        .compactMap { value -> String? in
                            guard let value, !value.isEmpty else { return nil }
                            return value
                        }
                        .joined(separator: " · ")
                    additional.append(UsageWindow(
                        kind: kind,
                        usedPercentage: used,
                        resetsAt: resetsAt,
                        message: nil,
                        label: label.isEmpty ? nil : label
                    ))
                }
            }
        }

        if fiveHour.usedPercentage != nil || weekly.usedPercentage != nil {
            if fiveHour.usedPercentage == nil { fiveHour.message = nil }
            if weekly.usedPercentage == nil { weekly.message = nil }
        }

        var snapshot = AgentUsageSnapshot(
            agent: .gemini,
            fiveHour: fiveHour,
            weekly: weekly,
            detail: "Antigravity",
            additional: additional,
            source: .client,
            clientVersion: clientVersion
        )
        if snapshot.windows.isEmpty {
            snapshot = AgentUsageSnapshot.failure(.gemini, message: "No usage limits reported")
            snapshot.clientVersion = clientVersion
            snapshot.issue = .noLimits
        }
        return snapshot
    }

    private static func extractJSONObject(from text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            return nil
        }
        return Data(trimmed[start...end].utf8)
    }

    private static func isPrimaryGroup(_ group: AgyUsageEnvelope.Group) -> Bool {
        if let name = group.name, name.localizedCaseInsensitiveContains("gemini") {
            return true
        }
        return (group.buckets ?? []).contains { bucket in
            (bucket.id ?? "").lowercased().hasPrefix("gemini")
        }
    }

    private static func isFiveHour(_ bucket: AgyUsageEnvelope.Bucket) -> Bool {
        let window = (bucket.window ?? "").lowercased()
        let id = (bucket.id ?? "").lowercased()
        let name = (bucket.name ?? "").lowercased()
        return window == "5h" || window == "five_hour" || id.hasSuffix("-5h") || name.contains("five hour")
    }

    private static func isWeekly(_ bucket: AgyUsageEnvelope.Bucket) -> Bool {
        let window = (bucket.window ?? "").lowercased()
        let id = (bucket.id ?? "").lowercased()
        let name = (bucket.name ?? "").lowercased()
        return window == "weekly" || window == "week" || window == "7d" || id.hasSuffix("-weekly") || name.contains("weekly")
    }

    private static func orderedBuckets(_ buckets: [AgyUsageEnvelope.Bucket]) -> [AgyUsageEnvelope.Bucket] {
        func rank(_ bucket: AgyUsageEnvelope.Bucket) -> Int {
            if isFiveHour(bucket) { return 0 }
            if isWeekly(bucket) { return 1 }
            return 2
        }
        return buckets.enumerated().sorted { lhs, rhs in
            let left = rank(lhs.element), right = rank(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
    }

    static func usedPercentage(from remainingFraction: Double?) -> Double? {
        guard let remainingFraction, remainingFraction.isFinite else { return nil }
        let clamped = min(1, max(0, remainingFraction))
        let used = (1 - clamped) * 100
        return used == 0 ? 0 : used
    }
}

private struct AgyUsageEnvelope: Decodable {
    let status: String?
    let error: String?
    let command: Command?

    struct Command: Decodable {
        let name: String?
        let data: DataPayload?
    }

    struct DataPayload: Decodable {
        let description: String?
        let groups: [Group]?
    }

    struct Group: Decodable {
        let name: String?
        let description: String?
        let buckets: [Bucket]?
    }

    struct Bucket: Decodable {
        let id: String?
        let name: String?
        let description: String?
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id, name, description, window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }
}
