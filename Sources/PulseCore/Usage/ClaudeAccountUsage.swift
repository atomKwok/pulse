import Foundation

actor ClaudeAccountUsage: UsageProbing, HistoryProviding {
    private let tokens = LocalTokenReader()

    func fetchHistory() async -> TokenHistory? {
        await tokens.history(in: [SessionLocations().claude.appendingPathComponent("projects")])
    }

    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
        let locations = SessionLocations()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let profile = Self.read(locations.profile)
        let account = profile?["oauthAccount"] as? [String: Any]
        let tier = [account?["organizationRateLimitTier"], account?["userRateLimitTier"], account?["organizationType"]].compactMap { $0 as? String }.joined(separator: " ")
        let plan = ["Max", "Pro", "Team", "Enterprise", "Free"].first { tier.localizedCaseInsensitiveContains($0) }
        let candidates = ProcessRunner.installations("claude", directories: ProcessRunner.pathDirectories())
        let result = await Self.cli(plan: plan, candidates: candidates)
        if !result.windows.isEmpty || result.issue == .signedOut { return result }
        let url = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        if !locations.customProfile, let history = Self.read(url),
           var snapshot = Self.desktop(history, org: account?["organizationUuid"] as? String, plan: plan) {
            snapshot.clientVersion = result.clientVersion
            snapshot.issue = result.issue
            return snapshot
        }
        return result
    }

    private static func read(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), data.count < 4194304 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func cli(plan: String?, candidates: [String]) async -> AgentUsageSnapshot {
        let input = """
        {"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}
        {"type":"control_request","request_id":"limits","request":{"subtype":"get_usage","skip_behaviors":true}}

        """
        let args = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                    "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#]
        let home = FileManager.default.homeDirectoryForCurrentUser
        var failure = AgentUsageSnapshot.failure(.claude, message: "Plan limits unavailable")
        failure.detail = plan
        failure.issue = .missing
        for path in candidates {
            let output: String
            do {
                output = try await ProcessRunner.run(executable: path, arguments: args, input: input,
                                                     timeout: 15, currentDirectory: home)
            } catch ProcessRunnerError.timedOut {
                failure.issue = .timedOut
                return failure
            } catch {
                failure.issue = .failed
                return failure
            }
            let version = clientVersion(output)
            if var snapshot = clientReading(output, plan: plan) {
                snapshot.clientVersion = version
                if snapshot.windows.isEmpty { snapshot.issue = .signedOut }
                return snapshot
            }
            failure.clientVersion = version
            // Never switch clients after an authentication or transport failure.
            guard unsupportedUsage(output) else {
                failure.issue = output.contains("rate_limits_available") ? .noLimits : .invalid
                return failure
            }
            failure.issue = .unsupported
        }
        return failure
    }

    private static func clientVersion(_ output: String) -> ClientVersion? {
        for line in output.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let reply = obj["response"] as? [String: Any], reply["request_id"] as? String == "init",
                  let result = reply["response"] as? [String: Any] else { continue }
            return ClientVersion(result["claude_code_version"] as? String)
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
        var snapshot = AgentUsageSnapshot(agent: .claude, fiveHour: window("fh", .fiveHour),
            weekly: window("sd", .weekly), detail: [plan, "Desktop history"].compactMap { $0 }.joined(separator: " · "),
            additional: [window("so", .opus), window("sn", .sonnet)].filter { $0.usedPercentage != nil }, source: .desktop)
        if let stamp = sample["t"] as? Double { snapshot.measuredAt = Date(timeIntervalSince1970: stamp / 1000) }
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
