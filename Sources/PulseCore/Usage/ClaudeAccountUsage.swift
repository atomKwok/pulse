import Foundation

actor ClaudeAccountUsage: PlanReportingProbe {
    private let tokens = LocalTokenReader()

    func fetch(trigger: RefreshTrigger, reportPlan: @Sendable (AgentUsageSnapshot) async -> Void) async -> AgentUsageSnapshot {
        let locations = SessionLocations()
        async let local = tokens.history(in: [locations.claude.appendingPathComponent("projects")])
        var snapshot = await planLimits(locations)
        if !snapshot.windows.isEmpty { await reportPlan(snapshot) }
        snapshot.tokenHistory = await local
        if snapshot.windows.isEmpty && snapshot.tokenHistory != nil { snapshot.source = .localTokens }
        return snapshot
    }

    private func planLimits(_ locations: SessionLocations) async -> AgentUsageSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let profile = Self.read(locations.profile)
        let account = profile?["oauthAccount"] as? [String: Any]
        let tier = [account?["organizationRateLimitTier"], account?["userRateLimitTier"], account?["organizationType"]].compactMap { $0 as? String }.joined(separator: " ")
        let plan = ["Max", "Pro", "Team", "Enterprise", "Free"].first { tier.localizedCaseInsensitiveContains($0) }
        if let result = await cli(plan: plan) { return result }
        let url = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        if !locations.customProfile, let history = Self.read(url),
           let snapshot = Self.desktop(history, org: account?["organizationUuid"] as? String, plan: plan) {
            return snapshot
        }
        var snapshot = AgentUsageSnapshot.failure(.claude, message: "Plan limits unavailable")
        snapshot.detail = plan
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
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let primary = ProcessRunner.which("claude") else { return nil }
        let native = home.appendingPathComponent(".local/bin/claude")
        let alternate = FileManager.default.isExecutableFile(atPath: native.path)
            && native.resolvingSymlinksInPath() != URL(fileURLWithPath: primary).resolvingSymlinksInPath()
        let candidates = alternate ? [primary, native.path] : [primary]
        for path in candidates {
            guard let output = try? await ProcessRunner.run(executable: path, arguments: args, input: input,
                timeout: 15, currentDirectory: home) else { return nil }
            if let snapshot = Self.clientReading(output, plan: plan) { return snapshot }
            // An older PATH installation can shadow the native client. Only
            // retry an unsupported command, never an account or network error.
            guard Self.unsupportedUsage(output) else { break }
        }
        return nil
    }

    static func unsupportedUsage(_ output: String) -> Bool {
        output.split(separator: "\n").contains { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "control_response",
                  let reply = obj["response"] as? [String: Any], reply["request_id"] as? String == "limits",
                  reply["subtype"] as? String == "error", let error = reply["error"] as? String else { return false }
            return error.localizedCaseInsensitiveContains("unsupported control request subtype: get_usage")
        }
    }

    static func clientSignedOut(_ output: String) -> Bool {
        output.split(separator: "\n").contains { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "control_response",
                  let reply = obj["response"] as? [String: Any], reply["request_id"] as? String == "init",
                  let result = reply["response"] as? [String: Any],
                  let account = result["account"] as? [String: Any] else { return false }
            return account["tokenSource"] as? String == "none"
        }
    }

    static func clientReading(_ output: String, plan: String?) -> AgentUsageSnapshot? {
        if clientSignedOut(output) { return .failure(.claude, message: "Sign in to Claude Code to see plan limits.") }
        for line in output.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "control_response",
                  let reply = obj["response"] as? [String: Any], reply["request_id"] as? String == "limits",
                  reply["subtype"] as? String == "success",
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
        guard let org, !org.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let version = history["version"] as? Int, [1, 2].contains(version),
              let samples = history["samples"] as? [[String: Any]] else { return nil }
        let now = Date().timeIntervalSince1970
        let valid = samples.filter { sample in
            guard let t = sample["t"] as? Double, (0..<1800).contains(now - t / 1000) else { return false }
            return sample["org"] as? String == org
        }
        guard let sample = valid.max(by: { ($0["t"] as? Double ?? 0) < ($1["t"] as? Double ?? 0) }) else { return nil }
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
                        resetsAt: UsageTimestamp.parseISODate(quota?.resetsAt), message: nil)
        }
        let reading = AgentUsageSnapshot(agent: .claude, fiveHour: window(fiveHour, .fiveHour),
            weekly: window(sevenDay, .weekly), detail: plan,
            additional: [window(opus, .opus), window(sonnet, .sonnet)].filter { $0.usedPercentage != nil })
        return reading.windows.isEmpty ? .failure(.claude, message: "No usage limits reported") : reading
    }
}
