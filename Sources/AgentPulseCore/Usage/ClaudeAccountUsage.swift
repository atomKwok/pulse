import Foundation

actor ClaudeAccountUsage: UsageProbing {
    private let legacy = ClaudeUsageProbe()
    private var retryCLI = Date.distantPast

    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations = SessionLocations()
        let profile = Self.read(locations.profile)
        let account = profile?["oauthAccount"] as? [String: Any]
        let tier = [account?["organizationRateLimitTier"], account?["userRateLimitTier"], account?["organizationType"]].compactMap { $0 as? String }.joined(separator: " ")
        let plan = ["Max", "Pro", "Team", "Enterprise", "Free"].first { tier.localizedCaseInsensitiveContains($0) }
        if Date() >= retryCLI || trigger == .manual {
            if let result = await cli(plan: plan) { return result }
            retryCLI = Date().addingTimeInterval(1800)
        }
        let url = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        if !locations.customProfile, let history = Self.read(url),
           let snapshot = Self.desktop(history, org: account?["organizationUuid"] as? String, plan: plan) {
            return snapshot
        }
        var snapshot = await legacy.fetch(trigger: trigger)
        if !snapshot.windows.isEmpty { snapshot.source = .account }
        if snapshot.detail == nil { snapshot.detail = plan }
        return snapshot
    }

    private static func read(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), data.count < 4194304 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func cli(plan: String?) async -> AgentUsageSnapshot? {
        let input = """
        {"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}
        {"type":"control_request","request_id":"limits","request":{"subtype":"get_usage","skip_behaviors":true}}

        """
        let args = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                    "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#]
        guard let output = try? await ProcessRunner.run(executable: "claude", arguments: args, input: input,
            timeout: 15, currentDirectory: FileManager.default.homeDirectoryForCurrentUser) else { return nil }
        for line in output.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let reply = obj["response"] as? [String: Any], reply["request_id"] as? String == "limits",
                  let result = reply["response"] as? [String: Any], result["rate_limits_available"] as? Bool == true,
                  let limits = result["rate_limits"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: limits),
                  let parsed = try? JSONDecoder().decode(ClaudeUsageResponse.self, from: data) else { continue }
            var snapshot = parsed.snapshot(plan: plan)
            snapshot.source = .client
            if !snapshot.windows.isEmpty { return snapshot }
        }
        return nil
    }

    static func desktop(_ history: [String: Any], org: String?, plan: String?) -> AgentUsageSnapshot? {
        guard let version = history["version"] as? Int, [1, 2].contains(version),
              let samples = history["samples"] as? [[String: Any]], let sample = samples.last,
              let t = sample["t"] as? Double, (0..<1800).contains(Date().timeIntervalSince1970 - t / 1000),
              org == nil || sample["org"] as? String == org else { return nil }
        let values = version == 1 ? sample : sample["u"] as? [String: Any] ?? [:]
        func window(_ name: String, _ kind: UsageWindowKind) -> UsageWindow {
            UsageWindow(kind: kind, usedPercentage: values[name] as? Double, resetsAt: nil, message: nil)
        }
        let snapshot = AgentUsageSnapshot(agent: .claude, fiveHour: window("fh", .fiveHour),
            weekly: window("sd", .weekly), detail: [plan, "Desktop history"].compactMap { $0 }.joined(separator: " · "),
            additional: [window("so", .opus), window("sn", .sonnet)].filter { $0.usedPercentage != nil }, source: .desktop)
        return snapshot.windows.isEmpty ? nil : snapshot
    }
}

extension ClaudeUsageResponse {
    func snapshot(plan: String?) -> AgentUsageSnapshot {
        func window(_ quota: ClaudeQuotaData?, _ kind: UsageWindowKind) -> UsageWindow {
            UsageWindow(kind: kind, usedPercentage: quota?.utilization,
                        resetsAt: ClaudeUsageProbe.parseISODate(quota?.resetsAt), message: nil)
        }
        let reading = AgentUsageSnapshot(agent: .claude, fiveHour: window(fiveHour, .fiveHour),
            weekly: window(sevenDay, .weekly), detail: plan,
            additional: [window(opus, .opus), window(sonnet, .sonnet)].filter { $0.usedPercentage != nil })
        return reading.windows.isEmpty ? .failure(.claude, message: "No usage limits reported") : reading
    }
}
