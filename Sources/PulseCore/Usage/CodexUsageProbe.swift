import Foundation

/// Fetches Codex's current 5-hour and weekly rate-limit windows by speaking
/// JSON-RPC to `codex app-server` over stdio, riding on the CLI's existing
/// login — no credential handling of our own.
struct CodexUsageProbe: UsageProbing, HistoryProviding {
    private let tokens = LocalTokenReader(agent: .codex)
    private static let responseTimeout: Duration = .seconds(15)

    func fetchHistory() async -> TokenHistory? {
        let root = SessionLocations().codex
        return await tokens.history(in: [root.appendingPathComponent("sessions"),
                                         root.appendingPathComponent("archived_sessions")])
    }

    func fetch(trigger: RefreshTrigger = .automatic) async -> AgentUsageSnapshot {
        var version: ClientVersion?
        var measuredAt: Date?
        var issue: PlanIssue?
        let limits: CodexRateLimits
        do {
            limits = try await fetchRateLimits(version: &version)
        } catch {
            let message: String
            switch error {
            case ProcessRunnerError.executableNotFound: issue = .missing; message = "Client is not installed or not on PATH."
            case ProcessRunnerError.timedOut: issue = .timedOut; message = "Account check timed out."
            default:
                let lower = error.localizedDescription.lowercased()
                if lower.contains("auth") || lower.contains("log in") || lower.contains("logged") {
                    issue = .signedOut
                    message = "Not logged in"
                } else if lower.contains("429") || lower.contains("rate limit") {
                    issue = .limited
                    message = "Rate limit reached"
                } else { issue = .failed; message = "Account usage unavailable" }
            }
            guard issue != .signedOut, let recent = recentLimits() else {
                var failed = AgentUsageSnapshot.failure(.codex, message: message)
                failed.clientVersion = version
                failed.issue = issue
                return failed
            }
            limits = recent.limits
            measuredAt = recent.date
        }
        let cached = measuredAt != nil
        if limits.fiveHour == nil && limits.weekly == nil && limits.extras.isEmpty { issue = .noLimits }
        return AgentUsageSnapshot(
            agent: .codex,
            fiveHour: UsageWindow(
                kind: .fiveHour,
                usedPercentage: limits.fiveHour?.usedPercent,
                resetsAt: limits.fiveHour?.resetsAt,
                message: limits.fiveHour == nil && limits.weekly == nil ? "No usage limits reported" : nil
            ),
            weekly: UsageWindow(
                kind: .weekly,
                usedPercentage: limits.weekly?.usedPercent,
                resetsAt: limits.weekly?.resetsAt,
                message: limits.weekly == nil ? "No weekly limit returned." : nil
            ),
            detail: [limits.planType?.capitalized, cached ? "Recent session" : nil].compactMap { $0 }.joined(separator: " · "),
            additional: limits.extras, source: cached ? .session : .client,
            clientVersion: version, issue: issue, measuredAt: measuredAt
        )
    }

    private func fetchRateLimits(version: inout ClientVersion?) async throws -> CodexRateLimits {
        guard let executable = ProcessRunner.which("codex") else {
            throw ProcessRunnerError.executableNotFound("codex")
        }

        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let processTerminator = ProcessTerminator(process: process)

        // A read-only sandbox and noninteractive approval policy keep the
        // background probe inert; launching from home avoids trust prompts.
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-s", "read-only", "-a", "never", "app-server"]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = ProcessRunner.environment()

        try process.run()
        defer {
            processTerminator.terminate()
        }

        let lines = stdout.fileHandleForReading.bytes.lines

        try writeJSONLine([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": "pulse",
                    "version": PulseVersion.current,
                ],
            ],
        ], to: stdin.fileHandleForWriting)

        let handshake = try await readJSONRPCResponse(
            withID: 1,
            from: lines,
            timeout: Self.responseTimeout,
            onTimeout: { processTerminator.terminate() }
        )

        let server = handshake["result"] as? [String: Any]
        version = ClientVersion(server?["userAgent"] as? String)
        try writeJSONLine([
            "jsonrpc": "2.0",
            "method": "initialized",
            "params": [:],
        ], to: stdin.fileHandleForWriting)

        try writeJSONLine(["jsonrpc": "2.0", "id": 3, "method": "account/read",
                           "params": ["refreshToken": false]], to: stdin.fileHandleForWriting)
        let accountReply = try? await readJSONRPCResponse(withID: 3, from: lines, timeout: Self.responseTimeout,
            onTimeout: { processTerminator.terminate() })
        let accountResult = accountReply?["result"] as? [String: Any]
        let account = accountResult?["account"] as? [String: Any]
        if accountResult?["account"] is NSNull {
            throw ProcessRunnerError.invalidResponse("Not logged in")
        }
        guard process.isRunning else { throw ProcessRunnerError.invalidResponse("Account unavailable") }

        try writeJSONLine([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "account/rateLimits/read",
            "params": [:],
        ], to: stdin.fileHandleForWriting)

        let payload = try await readJSONRPCResponse(
            withID: 2,
            from: lines,
            timeout: Self.responseTimeout,
            onTimeout: { processTerminator.terminate() }
        )
        guard let result = payload["result"] as? [String: Any] else {
            throw ProcessRunnerError.invalidResponse("Account limits unavailable")
        }
        return try decodeLimits(result, plan: account?["planType"] as? String)
    }

    func decodeLimits(_ result: [String: Any], plan: String?) throws -> CodexRateLimits {
        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        guard let main = (buckets?["codex"] ?? result["rateLimits"]) as? [String: Any] else {
            throw ProcessRunnerError.invalidResponse("Account limits unavailable")
        }
        var limits = CodexRateLimits(primary: parseWindow(main["primary"]), secondary: parseWindow(main["secondary"]),
                                     planType: plan ?? main["planType"] as? String)
        if let individual = main["individualLimit"] as? [String: Any],
           let remaining = numericValue(individual["remainingPercent"]) {
            limits.extras.append(UsageWindow(kind: .individual, usedPercentage: min(100, max(0, 100 - remaining)),
                resetsAt: numericValue(individual["resetsAt"]).map(Date.init(timeIntervalSince1970:)), message: nil))
        }
        for key in (buckets ?? [:]).keys.sorted() where key != "codex" {
            guard let bucket = buckets?[key] as? [String: Any] else { continue }
            for slot in ["primary", "secondary"] {
                guard let value = parseWindow(bucket[slot]) else { continue }
                let kind: UsageWindowKind = value.durationMinutes == 10080 ? .weekly : .fiveHour
                let duration = value.durationMinutes.map { $0 == 10080 ? "Week" : $0 == 300 ? "5h" : "\(Int($0))m" } ?? slot
                limits.extras.append(UsageWindow(kind: kind, usedPercentage: value.usedPercent,
                    resetsAt: value.resetsAt, message: nil, label: key + " · " + duration))
            }
        }
        return limits
    }

    func parseWindow(_ value: Any?) -> CodexRateLimitWindow? {
        guard let window = value as? [String: Any] else {
            return nil
        }
        guard let usedPercent = numericValue(window["usedPercent"]) else {
            return nil
        }
        let resetsAt = numericValue(window["resetsAt"]).map(Date.init(timeIntervalSince1970:))
        return CodexRateLimitWindow(
            usedPercent: min(100, max(0, usedPercent)),
            resetsAt: resetsAt,
            durationMinutes: numericValue(window["windowDurationMins"])
        )
    }

    func numericValue(_ value: Any?) -> Double? {
        let number: Double?
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() {
            number = value.doubleValue
        } else {
            number = (value as? String).flatMap(Double.init)
        }
        guard let number, number.isFinite, abs(number) < 1e12 else { return nil }
        return number
    }
}

private final class ProcessTerminator: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()

    init(process: Process) {
        self.process = process
    }

    func terminate() {
        lock.lock()
        defer { lock.unlock() }

        guard process.isRunning else {
            return
        }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

struct CodexRateLimits {
    let primary: CodexRateLimitWindow?
    let secondary: CodexRateLimitWindow?
    let planType: String?
    var extras: [UsageWindow] = []

    /// The app-server's `primary` and `secondary` labels are not fixed to a
    /// particular duration. Recent Codex versions return a weekly window as
    /// `primary` and omit `secondary`, so select windows by their duration.
    /// Older responses without duration metadata retain the original ordering.
    var fiveHour: CodexRateLimitWindow? {
        window(withDurationMinutes: 5 * 60, legacy: primary)
    }

    var weekly: CodexRateLimitWindow? {
        window(withDurationMinutes: 7 * 24 * 60, legacy: secondary)
    }

    private func window(
        withDurationMinutes durationMinutes: Double,
        legacy: CodexRateLimitWindow?
    ) -> CodexRateLimitWindow? {
        let windows = [primary, secondary]
        guard windows.contains(where: { $0?.durationMinutes != nil }) else {
            return legacy
        }
        return windows.first { $0?.durationMinutes == durationMinutes } ?? nil
    }
}

struct CodexRateLimitWindow: Sendable, Equatable {
    let usedPercent: Double
    let resetsAt: Date?
    let durationMinutes: Double?
}

func writeJSONLine(_ object: [String: Any], to handle: FileHandle) throws {
    let data = try JSONSerialization.data(withJSONObject: object)
    try handle.write(contentsOf: data + Data([0x0A]))
}

func readJSONRPCResponse<S: AsyncSequence & Sendable>(
    withID id: Int,
    from lines: S,
    timeout: Duration? = nil,
    onTimeout: (@Sendable () -> Void)? = nil
) async throws -> [String: Any] where S.Element == String {
    guard let timeout else {
        return try await readJSONRPCResponseWithoutTimeout(withID: id, from: lines)
    }

    return try await withThrowingTaskGroup(of: JSONRPCPayload.self) { group in
        group.addTask {
            JSONRPCPayload(try await readJSONRPCResponseWithoutTimeout(withID: id, from: lines))
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            onTimeout?()
            throw ProcessRunnerError.timedOut("Codex app-server timed out waiting for response id \(id).")
        }

        defer {
            group.cancelAll()
        }

        guard let payload = try await group.next() else {
            throw ProcessRunnerError.invalidResponse("Codex app-server closed before returning response id \(id).")
        }
        return payload.value
    }
}

private struct JSONRPCPayload: @unchecked Sendable {
    let value: [String: Any]

    init(_ value: [String: Any]) {
        self.value = value
    }
}

private func readJSONRPCResponseWithoutTimeout<S: AsyncSequence & Sendable>(
    withID id: Int,
    from lines: S
) async throws -> [String: Any] where S.Element == String {
    for try await line in lines {
        try Task.checkCancellation()
        guard !line.isEmpty, let data = line.data(using: .utf8) else {
            continue
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            continue
        }

        guard let lineID = jsonRPCIntegerValue(json["id"]), lineID == id else {
            continue
        }

        if let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            throw ProcessRunnerError.invalidResponse(message)
        }
        return json
    }
    throw ProcessRunnerError.invalidResponse("Codex app-server closed before returning response id \(id).")
}

func jsonRPCIntegerValue(_ value: Any?) -> Int? {
    switch value {
    case let number as Int:
        return number
    case let number as NSNumber:
        return number.intValue
    case let string as String:
        return Int(string)
    default:
        return nil
    }
}
