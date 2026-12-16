import Foundation
import os

struct AntigravityUsageProvider: UsageProvider {
    let id: ProviderID = .antigravity
    let session: URLSession
    let lsSession: URLSession
    private static let log = os.Logger(subsystem: "com.eave.app", category: "AntigravityUsage")
    private static let localhostDelegate = LocalhostTrustDelegate()
    private static let defaultSession = URLSession(configuration: .ephemeral)
    private static let defaultLocalhostSession = URLSession(
        configuration: .ephemeral,
        delegate: localhostDelegate,
        delegateQueue: nil
    )

    init(session: URLSession? = nil, lsSession: URLSession? = nil) {
        self.session = session ?? Self.defaultSession
        self.lsSession = lsSession ?? session ?? Self.defaultLocalhostSession
    }

    // Helper to add timeout to async operations
    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    // Overload for optional return types
    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T?) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    func fetchSnapshot(now: Date) async throws -> UsageSnapshot {
        var snapshot = UsageSnapshot()
        snapshot.lastUpdated = now

        // The language server path needs no keychain token, so try it first —
        // reading the token item owned by the Gemini CLI otherwise triggers the
        // login keychain password prompt on every refresh.
        // LS discovery/transport failures are availability issues, not snapshot
        // errors — fall through to the keychain path rather than aborting.
        var lsSnapshot: UsageSnapshot?
        do {
            lsSnapshot = try await fetchFromLanguageServer(now: now)
        } catch {
            Self.log.info("Antigravity language server unavailable (\(error)) — falling back to keychain token path")
        }
        if let lsSnapshot {
            return lsSnapshot
        }

        let token = try await loadKeychainToken()
        guard let token else {
            throw UsageError.notConfigured("Antigravity not signed in")
        }

        return try await fetchFromCloudCode(token: token, now: now)
    }

    // MARK: - Keychain

    private func loadKeychainToken() async throws -> AntigravityKeychainToken? {
        // Use the `security` CLI — it matches the item's apple-tool partition grant, so no login-keychain password prompt (unlike SecItemCopyMatching).
        return try await withTimeout(seconds: 3) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            task.arguments = ["find-generic-password", "-a", "antigravity", "-s", "gemini", "-w"]

            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = Pipe()

            do { try task.run() } catch { return nil }

            let timeoutTask = Task {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                task.terminate()
            }

            // Blocking on waitUntilExit() defeats withTimeout cancellation and
            // strands the process on the cooperative pool; resume from the
            // termination handler instead and terminate on cancellation.
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    task.terminationHandler = { _ in
                        continuation.resume()
                    }
                }
            } onCancel: {
                task.terminate()
            }
            timeoutTask.cancel()

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard task.terminationStatus == 0,
                  let string = String(data: data, encoding: .utf8) else { return nil }

            return extractToken(from: string)
        }
    }

    func extractToken(from raw: String) -> AntigravityKeychainToken? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Try to unwrap go-keyring-base64
        var jsonString = trimmed
        if trimmed.hasPrefix("go-keyring-base64:") {
            let base64 = String(trimmed.dropFirst("go-keyring-base64:".count))
            if let data = Data(base64Encoded: base64),
               let str = String(data: data, encoding: .utf8) {
                jsonString = str
            }
        }

        // Parse JSON
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return AntigravityKeychainToken(accessToken: trimmed, refreshToken: nil, expiry: nil)
        }

        // Navigate to token object
        let source = (obj["token"] as? [String: Any]) ?? obj

        let access = ((source["access_token"] as? String) ?? (source["accessToken"] as? String) ?? (source["token"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let refresh = ((source["refresh_token"] as? String) ?? (source["refreshToken"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expiryStr = (source["expiry"] as? String) ?? (source["expires_at"] as? String) ?? (source["expiresAt"] as? String)
        let expiry = Self.date(expiryStr)

        guard let access, !access.isEmpty else {
            Self.log.info("Antigravity keychain item had no usable access token")
            return nil
        }

        return AntigravityKeychainToken(
            accessToken: access,
            refreshToken: refresh?.isEmpty == true ? nil : refresh,
            expiry: expiry
        )
    }

    // MARK: - Language Server

    private struct LSEndpoint {
        let scheme: String
        let port: Int
        let csrf: String
    }

    private func fetchFromLanguageServer(now: Date) async throws -> UsageSnapshot? {
        guard let (quota, endpoint) = try await fetchQuotaFromLanguageServer(now: now) else {
            Self.log.info("Antigravity LS: no endpoint answered the quota calls")
            return nil
        }
        Self.log.info("Antigravity LS: quota via \(endpoint.scheme, privacy: .public):\(endpoint.port, privacy: .public)")
        var snapshot = quota
        // Token usage is a separate, slower walk over conversation history; a failure or
        // timeout there must not take the quota gauges down with it.
        do {
            if let usage = try await withTimeout(seconds: 10, operation: { try await self.fetchTokenUsage(endpoint: endpoint, now: now) }) {
                snapshot.today = usage.today
                snapshot.week = usage.week
                snapshot.session = usage.session
            }
        } catch {
            Self.log.info("Antigravity token usage unavailable: \(String(describing: error), privacy: .public)")
        }
        return snapshot
    }

    private func fetchQuotaFromLanguageServer(now: Date) async throws -> (UsageSnapshot, LSEndpoint)? {
        return try await withTimeout(seconds: 8) {
            let discoveries = try await discoverLanguageServers()
            Self.log.info("Antigravity LS: discovered \(discoveries.count, privacy: .public) server(s): \(discoveries.map { "\($0.ports)" }.joined(separator: " "), privacy: .public)")

            if discoveries.isEmpty {
                return nil
            }

            for discovery in discoveries {
                var endpoints: [(scheme: String, port: Int)] = []
                for port in discovery.ports {
                    endpoints.append(("https", port))
                    endpoints.append(("http", port))
                }
                if let extPort = discovery.extensionPort {
                    endpoints.append(("http", extPort))
                }

                for endpoint in endpoints {
                    let ep = LSEndpoint(scheme: endpoint.scheme, port: endpoint.port, csrf: discovery.csrf)
                    switch await callLSResult(scheme: endpoint.scheme, port: endpoint.port, csrf: discovery.csrf, method: "RetrieveUserQuotaSummary") {
                    case .ok(let summary):
                        if let snapshot = parseQuotaSummary(summary, now: now) {
                            return (snapshot, ep)
                        }
                    case .transportError:
                        // Wrong scheme or unreachable port — skip remaining RPCs on this endpoint.
                        continue
                    case .httpError:
                        break
                    }

                    switch await callLSResult(scheme: endpoint.scheme, port: endpoint.port, csrf: discovery.csrf, method: "GetUserStatus") {
                    case .ok(let status):
                        if let snapshot = parseUserStatus(status, now: now) {
                            return (snapshot, ep)
                        }
                    case .transportError:
                        continue
                    case .httpError:
                        break
                    }

                    if case .ok(let fallback) = await callLSResult(scheme: endpoint.scheme, port: endpoint.port, csrf: discovery.csrf, method: "GetCommandModelConfigs"),
                       let snapshot = parseCommandModelConfigs(fallback, now: now) {
                        return (snapshot, ep)
                    }
                }
            }

            return nil
        }
    }

    struct LSDiscovery: Equatable {
        let ports: [Int]
        let csrf: String
        let extensionPort: Int?
    }

    static func matchesLanguageServerCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("language_server")
            && (lower.contains("antigravity") || lower.contains("antigravity-ide") || lower.contains("agy"))
    }

    private func discoverLanguageServers() async throws -> [LSDiscovery] {
        return try await withCheckedThrowingContinuation { continuation in
            Task.detached {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/ps")
                // pid + full command line only: far less output than `ps aux`.
                task.arguments = ["-axo", "pid=,args="]

                let pipe = Pipe()
                task.standardOutput = pipe

                do {
                    try task.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let timeoutTask = Task {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    task.terminate()
                }

                // Drain the pipe BEFORE waiting: with hundreds of processes the listing
                // exceeds the 64 KB pipe buffer, so waiting first deadlocks until the
                // timeout kills ps and only the head of the list is ever seen.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                timeoutTask.cancel()

                guard let output = String(data: data, encoding: .utf8) else {
                    Self.log.info("Antigravity LS: ps output not decodable (\(data.count, privacy: .public) bytes, status \(task.terminationStatus, privacy: .public))")
                    continuation.resume(returning: [])
                    return
                }

                var discoveries: [LSDiscovery] = []
                let lines = output.split(separator: "\n")
                var candidates = 0

                for line in lines {
                    let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                    guard parts.count >= 2 else { continue }

                    let pid = Int32(parts[0])
                    let command = parts[1...].joined(separator: " ")

                    guard Self.matchesLanguageServerCommand(command) else { continue }
                    candidates += 1

                    // The desktop client starts its language server with "--https_server_port 0"
                    // (a kernel-assigned port), so the command line alone may not name a port;
                    // ask lsof which ports that PID is actually listening on.
                    let listening = pid.map { Self.listeningPorts(pid: $0) } ?? []
                    if let discovery = parseLanguageServerCommand(String(command), fallbackPorts: listening) {
                        discoveries.append(discovery)
                    } else {
                        Self.log.info("Antigravity LS: candidate pid \(pid ?? -1, privacy: .public) skipped (listeningPorts=\(listening.count, privacy: .public))")
                    }
                }
                Self.log.info("Antigravity LS: ps scanned \(lines.count, privacy: .public) lines (status \(task.terminationStatus, privacy: .public)), \(candidates, privacy: .public) candidate(s), \(discoveries.count, privacy: .public) usable")

                continuation.resume(returning: discoveries)
            }
        }
    }

    func parseLanguageServerCommand(_ command: String, fallbackPorts: [Int] = []) -> LSDiscovery? {
        var ports: [Int] = []
        var csrf: String?
        var extensionPort: Int?

        // Flags appear either as "--name=value" (IDE) or "--name value" (desktop client).
        let args = command.split(separator: " ").map(String.init)
        var flags: [String: String] = [:]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                if let eq = arg.firstIndex(of: "=") {
                    let key = String(arg[arg.index(arg.startIndex, offsetBy: 2)..<eq])
                    let val = Self.stripQuotes(String(arg[arg.index(after: eq)...]))
                    flags[key] = val
                } else if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                    flags[String(arg.dropFirst(2))] = Self.stripQuotes(args[i + 1])
                    i += 1
                }
            }
            i += 1
        }

        for key in ["extension_server_port", "extension-server-port"] {
            if let p = flags[key].flatMap(Int.init), p > 0 {
                extensionPort = p
                if !ports.contains(p) { ports.append(p) }
            }
        }
        for key in ["port", "https_server_port", "https-server-port", "http_server_port", "http-server-port", "server_port", "server-port", "lsp_port", "lsp-port"] {
            if let p = flags[key].flatMap(Int.init), p > 0, !ports.contains(p) { ports.append(p) }
        }
        for p in fallbackPorts where p > 0 && !ports.contains(p) { ports.append(p) }
        csrf = flags["csrf_token"] ?? flags["csrf-token"]

        guard !ports.isEmpty, let csrf, !csrf.isEmpty else { return nil }

        return LSDiscovery(ports: ports, csrf: csrf, extensionPort: extensionPort)
    }

    private static func stripQuotes(_ s: String) -> String {
        guard s.count >= 2 else { return s }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            return String(s.dropFirst().dropLast())
        }
        return s
    }

    /// TCP ports `pid` is listening on, via `lsof -Fn` (one "n<addr>:<port>" line per socket).
    private static func listeningPorts(pid: Int32) -> [Int] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-p", "\(pid)", "-iTCP", "-sTCP:LISTEN", "-Fn"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run() } catch { return [] }
        // lsof normally returns in milliseconds; if it ever hangs (stuck mount, wedged
        // socket), kill it so the synchronous read below cannot block discovery forever.
        let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        watchdog.cancel()
        guard task.terminationStatus == 0, let out = String(data: data, encoding: .utf8) else { return [] }
        var ports: [Int] = []
        for line in out.split(separator: "\n") where line.hasPrefix("n") {
            if let colon = line.lastIndex(of: ":"), let p = Int(line[line.index(after: colon)...]), !ports.contains(p) {
                ports.append(p)
            }
        }
        return ports
    }

    private enum LSCallResult {
        case ok(Data)
        case httpError(Int)
        case transportError(String)
    }

    private func callLS(scheme: String, port: Int, csrf: String, method: String, params: [String: Any] = [:]) async throws -> Data? {
        if case .ok(let data) = await callLSResult(scheme: scheme, port: port, csrf: csrf, method: method, params: params) {
            return data
        }
        return nil
    }

    private func callLSResult(scheme: String, port: Int, csrf: String, method: String, params: [String: Any] = [:]) async -> LSCallResult {
        let baseURL = "\(scheme)://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService"
        let metadata = ["ideName": "antigravity", "extensionName": "antigravity", "ideVersion": "unknown", "locale": "en"]

        guard let url = URL(string: "\(baseURL)/\(method)") else { return .transportError("invalid URL") }

        var payload: [String: Any] = ["metadata": metadata]
        for (k, v) in params { payload[k] = v }
        let body = try? JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrf, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = body
        request.timeoutInterval = 2

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await lsSession.data(for: request)
        } catch {
            Self.log.info("Antigravity LS: \(scheme, privacy: .public):\(port, privacy: .public)/\(method, privacy: .public) transport error: \(error.localizedDescription, privacy: .public)")
            return .transportError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            Self.log.info("Antigravity LS: \(scheme, privacy: .public):\(port, privacy: .public)/\(method, privacy: .public) HTTP \(code, privacy: .public)")
            return .httpError(code)
        }

        return .ok(data)
    }

    // MARK: - Token usage from conversation history

    private struct TokenUsageWindows {
        var today = UsageTotals()
        var week = UsageTotals()
        var session = UsageTotals()
    }

    private static let stepDate: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let stepDatePlain = ISO8601DateFormatter()

    private static func number(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) ?? Int(Double(s) ?? 0) }
        return 0
    }

    private static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return stepDate.date(from: s) ?? stepDatePlain.date(from: s)
    }

    /// Walks every conversation the language server knows about that was touched in the
    /// last week, reads the per-response `metadata.modelUsage` counters the server records
    /// on each model reply, and prices them like the Claude/Codex log parsers do.
    ///
    /// Model ids in those counters are opaque placeholders ("MODEL_PLACEHOLDER_M298");
    /// `GetUserStatus` maps them to public ids ("gemini-3.7-flash-high") for pricing.
    private func fetchTokenUsage(endpoint: LSEndpoint, now: Date) async throws -> TokenUsageWindows? {
        let weekStart = now.addingTimeInterval(-7 * 86400)
        let sessionStart = now.addingTimeInterval(-5 * 3600)
        let cal = Calendar.current

        var modelIds: [String: String] = [:]
        if let statusData = try await callLS(scheme: endpoint.scheme, port: endpoint.port, csrf: endpoint.csrf, method: "GetUserStatus"),
           let status = try? JSONSerialization.jsonObject(with: statusData) as? [String: Any],
           let configs = ((status["userStatus"] as? [String: Any])?["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] {
            for c in configs {
                let alias = c["modelOrAlias"] as? [String: Any]
                guard let placeholder = (alias?["model"] as? String) ?? (alias?["alias"] as? String) else { continue }
                if let id = c["modelId"] as? String, !id.isEmpty { modelIds[placeholder] = id }
            }
        }

        Self.log.debug("Antigravity LS: \(modelIds.count, privacy: .public) model ids mapped")
        guard let listData = try await callLS(scheme: endpoint.scheme, port: endpoint.port, csrf: endpoint.csrf, method: "GetAllCascadeTrajectories") else {
            Self.log.info("Antigravity LS: GetAllCascadeTrajectories failed")
            return nil
        }
        guard let list = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
              let summaries = list["trajectorySummaries"] as? [String: [String: Any]] else {
            Self.log.info("Antigravity LS: unexpected trajectory list shape (\(listData.count, privacy: .public) bytes)")
            return nil
        }
        Self.log.debug("Antigravity LS: \(summaries.count, privacy: .public) trajectories")

        var windows = TokenUsageWindows()
        var seen = Set<String>()
        var replies = 0

        for (cascadeId, summary) in summaries {
            if let modified = Self.date(summary["lastModifiedTime"]), modified < weekStart { continue }
            let stepCount = Self.number(summary["stepCount"])
            guard stepCount > 0 else { continue }

            var start = 0
            while start < stepCount {
                let end = min(start + 50, stepCount)
                let params: [String: Any] = ["cascadeId": cascadeId, "startIndex": start, "endIndex": end]
                guard let data = try await callLS(scheme: endpoint.scheme, port: endpoint.port, csrf: endpoint.csrf, method: "GetCascadeTrajectorySteps", params: params),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let steps = obj["steps"] as? [[String: Any]] else {
                    Self.log.info("Antigravity LS: steps \(start, privacy: .public)-\(end, privacy: .public) of \(cascadeId, privacy: .public) failed")
                    break
                }

                for step in steps {
                    guard let meta = step["metadata"] as? [String: Any],
                          let usage = meta["modelUsage"] as? [String: Any],
                          let ts = Self.date(meta["createdAt"]), ts >= weekStart else { continue }
                    if let messageId = usage["messageId"] as? String {
                        if seen.contains(messageId) { continue }
                        seen.insert(messageId)
                    }
                    let input = Self.number(usage["inputTokens"])
                    let output = Self.number(usage["outputTokens"])
                    let cacheRead = min(input, Self.number(usage["cacheReadTokens"]))
                    guard input + output > 0 else { continue }

                    let placeholder = usage["model"] as? String ?? "unknown"
                    let model = modelIds[placeholder] ?? placeholder
                    let cost = ModelPricing.cost(model: model, inputTokens: input - cacheRead, outputTokens: output, cacheReadTokens: cacheRead)

                    func add(_ t: inout UsageTotals) {
                        t.inputTokens += input
                        t.outputTokens += output
                        if let cost { t.costUSD += cost } else { t.hasUnpricedModel = true }
                    }
                    add(&windows.week)
                    if cal.isDate(ts, inSameDayAs: now) { add(&windows.today) }
                    if ts >= sessionStart { add(&windows.session) }
                    replies += 1
                }
                if steps.isEmpty { break }
                start = end
            }
        }

        Self.log.info("Antigravity token usage: \(replies, privacy: .public) replies, week \(windows.week.totalTokens, privacy: .public) tokens")
        return windows
    }

    func parseQuotaSummary(_ data: Data, now: Date) -> UsageSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let groups = (obj["response"] as? [String: Any])?["groups"] as? [[String: Any]] ?? obj["groups"] as? [[String: Any]]
        guard let groups else { return nil }

        var pooled: [String: (fraction: Double, resetTime: Date?)] = [:]

        let bucketMap: [String: (pool: String, label: String)] = [
            "gemini-5h": ("gemini", "Session"),
            "gemini-weekly": ("gemini", "Weekly"),
            "1p-5h": ("gemini", "Session"),
            "1p-weekly": ("gemini", "Weekly"),
            "3p-5h": ("claude", "Session"),
            "3p-weekly": ("claude", "Weekly")
        ]

        var models: [ModelUsage] = []
        var diagEntries: [String] = []

        for group in groups {
            let groupHint = Self.groupHint(group)
            guard let buckets = group["buckets"] as? [[String: Any]] else {
                diagEntries.append("group(\(groupHint)):no-buckets")
                continue
            }
            for bucket in buckets {
                let id = (bucket["bucketId"] as? String) ?? (bucket["id"] as? String) ?? ""
                let spec = bucketMap[id] ?? Self.inferBucketSpec(bucketId: id, bucket: bucket, groupHint: groupHint)
                let fraction = Self.doubleValue(bucket["remainingFraction"])
                let diagPool = spec?.pool ?? "unmatched"
                let diagLabel = spec?.label ?? "?"
                diagEntries.append("\(id)->\(diagPool)/\(diagLabel)=\(fraction.map { String(format: "%.2f", $0) } ?? "nil")")

                guard let spec, let fraction, fraction.isFinite else { continue }

                let resetTime = Self.date(bucket["resetTime"])
                let poolKey = "\(spec.pool)-\(spec.label.lowercased())"
                if let existing = pooled[poolKey] {
                    if fraction < existing.fraction {
                        pooled[poolKey] = (fraction, resetTime)
                    }
                } else {
                    pooled[poolKey] = (fraction, resetTime)
                }
            }
        }

        let topKeys = obj.keys.sorted().joined(separator: ",")
        Self.log.info("Antigravity quotaSummary: keys=[\(topKeys, privacy: .public)] \(groups.count, privacy: .public) group(s), buckets: [\(diagEntries.joined(separator: ", "), privacy: .public)]")

        for (pool, label) in [("gemini", "Session"), ("gemini", "Weekly"), ("claude", "Session"), ("claude", "Weekly")] {
            let key = "\(pool)-\(label.lowercased())"
            guard let entry = pooled[key] else { continue }
            let usedPct = (1 - max(0, min(1, entry.fraction))) * 100
            models.append(ModelUsage(model: label, totals: UsageTotals(
                inputTokens: Int(usedPct),
                outputTokens: 0,
                costUSD: entry.fraction,
                isPercentage: true
            ), pool: pool, resetsAt: entry.resetTime))
        }

        guard !models.isEmpty else { return nil }

        var snapshot = UsageSnapshot()
        snapshot.lastUpdated = now
        snapshot.models = models

        // Populate limits for gemini pool (primary); claude pool limits would overwrite so skip
        if let entry = pooled["gemini-session"] {
            let usedPct = (1 - max(0, min(1, entry.fraction))) * 100
            snapshot.sessionLimit = UsageLimit(used: usedPct, limit: 100, resetsAt: entry.resetTime)
        }
        if let entry = pooled["gemini-weekly"] {
            let usedPct = (1 - max(0, min(1, entry.fraction))) * 100
            snapshot.weekLimit = UsageLimit(used: usedPct, limit: 100, resetsAt: entry.resetTime)
        }

        return snapshot
    }

    private static func doubleValue(_ v: Any?) -> Double? {
        if let num = v as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.doubleValue
        }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func groupHint(_ group: [String: Any]) -> String {
        var parts: [String] = []
        for key in ["groupId", "id", "displayName", "label", "title", "name"] {
            if let s = group[key] as? String, !s.isEmpty { parts.append(s) }
        }
        if let models = group["models"] as? [String] {
            parts.append(contentsOf: models)
        } else if let models = group["modelLabels"] as? [String] {
            parts.append(contentsOf: models)
        } else if let models = group["modelIds"] as? [String] {
            parts.append(contentsOf: models)
        }
        return parts.joined(separator: " ")
    }

    private static func inferBucketSpec(bucketId: String, bucket: [String: Any], groupHint: String) -> (pool: String, label: String)? {
        let lowerId = bucketId.lowercased()
        let lowerGroup = groupHint.lowercased()
        let bucketText = [
            lowerId,
            (bucket["label"] as? String)?.lowercased() ?? "",
            (bucket["displayName"] as? String)?.lowercased() ?? "",
            (bucket["window"] as? String)?.lowercased() ?? "",
            (bucket["period"] as? String)?.lowercased() ?? ""
        ].joined(separator: " ")

        let pool: String?
        if lowerId.contains("3p") || lowerId.contains("claude") || lowerId.contains("gpt") || lowerId.contains("anthropic") {
            pool = "claude"
        } else if lowerId.contains("gemini") || lowerId.contains("1p") || lowerId.contains("google") {
            pool = "gemini"
        } else if lowerGroup.contains("claude") || lowerGroup.contains("gpt") || lowerGroup.contains("3p") {
            pool = "claude"
        } else if lowerGroup.contains("gemini") || lowerGroup.contains("1p") || lowerGroup.contains("neon") || lowerGroup.contains("carbon") || lowerGroup.contains("hydrogen") {
            pool = "gemini"
        } else {
            pool = nil
        }

        let label: String?
        if bucketText.contains("week") || bucketText.contains("7d") || bucketText.contains("168h") {
            label = "Weekly"
        } else if bucketText.contains("5h") || bucketText.contains("five") || bucketText.contains("session") || bucketText.contains("hour") {
            label = "Session"
        } else if let durStr = (bucket["windowDuration"] as? String) ?? (bucket["periodDuration"] as? String),
                  durStr.hasSuffix("s"), let secs = Double(durStr.dropLast()) {
            label = secs >= 86400 ? "Weekly" : "Session"
        } else {
            label = nil
        }

        guard let pool, let label else { return nil }
        return (pool, label)
    }

    func parseUserStatus(_ data: Data, now: Date) -> UsageSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userStatus = obj["userStatus"] as? [String: Any] else { return nil }

        var configs: [AntigravityModelConfig] = []

        if let cascade = userStatus["cascadeModelConfigData"] as? [String: Any],
           let clientConfigs = cascade["clientModelConfigs"] as? [[String: Any]] {
            for config in clientConfigs {
                if let modelConfig = parseModelConfig(config) {
                    configs.append(modelConfig)
                }
            }
        }

        guard !configs.isEmpty else { return nil }
        return buildSnapshot(from: configs, now: now)
    }

    func parseCommandModelConfigs(_ data: Data, now: Date) -> UsageSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientConfigs = obj["clientModelConfigs"] as? [[String: Any]] else { return nil }

        var configs: [AntigravityModelConfig] = []
        for config in clientConfigs {
            if let modelConfig = parseModelConfig(config) {
                configs.append(modelConfig)
            }
        }

        guard !configs.isEmpty else { return nil }
        return buildSnapshot(from: configs, now: now)
    }

    private func parseModelConfig(_ obj: [String: Any]) -> AntigravityModelConfig? {
        guard let label = (obj["label"] as? String)?.trimmingCharacters(in: .whitespaces),
              !label.isEmpty else { return nil }

        let modelID = (obj["modelOrAlias"] as? [String: Any])?["model"] as? String
        let quota = obj["quotaInfo"] as? [String: Any]
        let remainingFraction = quota?["remainingFraction"] as? Double ?? 0
        let resetTime = Self.date(quota?["resetTime"])

        return AntigravityModelConfig(label: label, modelID: modelID, remainingFraction: remainingFraction, resetTime: resetTime)
    }

    // MARK: - Cloud Code API

    private enum CloudCodeCallResult {
        case ok(Data)
        case authError(Int)
        case httpError(Int)
        case transportError(String)
    }

    func fetchFromCloudCode(token: AntigravityKeychainToken, now: Date) async throws -> UsageSnapshot {
        return try await withThrowingTaskGroup(of: UsageSnapshot.self) { group in
            group.addTask {
                let baseURLs = [
                    "https://daily-cloudcode-pa.googleapis.com",
                    "https://cloudcode-pa.googleapis.com"
                ]

                var sawAuthError = false
                var merged: UsageSnapshot?

                func hasBothPools(_ snap: UsageSnapshot) -> Bool {
                    let pools = Set(snap.models.compactMap(\.pool))
                    return pools.contains("gemini") && pools.contains("claude")
                }

                func merge(_ base: UsageSnapshot?, with incoming: UsageSnapshot) -> UsageSnapshot {
                    guard var result = base else { return incoming }
                    let existingKeys = Set(result.models.map { "\($0.pool ?? ""):\($0.model)" })
                    for model in incoming.models {
                        let key = "\(model.pool ?? ""):\(model.model)"
                        if !existingKeys.contains(key) {
                            result.models.append(model)
                        }
                    }
                    if result.sessionLimit == nil { result.sessionLimit = incoming.sessionLimit }
                    if result.weekLimit == nil { result.weekLimit = incoming.weekLimit }
                    return result
                }

                // Try quota summary first (authoritative)
                for baseURL in baseURLs {
                    switch await self.cloudCodeCall(path: "/v1internal:retrieveUserQuotaSummary", baseURL: baseURL, token: token) {
                    case .ok(let data):
                        if let parsed = self.parseQuotaSummary(data, now: now) {
                            Self.log.info("Antigravity CloudCode: quota from \(baseURL, privacy: .public)/retrieveUserQuotaSummary (\(parsed.models.count, privacy: .public) model entries)")
                            merged = merge(merged, with: parsed)
                            if let merged, hasBothPools(merged) { return merged }
                        } else {
                            Self.log.info("Antigravity CloudCode: \(baseURL, privacy: .public)/retrieveUserQuotaSummary returned unparseable or empty quota (\(data.count, privacy: .public) bytes)")
                        }
                    case .authError:
                        sawAuthError = true
                    case .httpError, .transportError:
                        break
                    }
                }

                // Fall back to fetchAvailableModels (also fills any pool missing from quotaSummary)
                for baseURL in baseURLs {
                    switch await self.cloudCodeCall(path: "/v1internal:fetchAvailableModels", baseURL: baseURL, token: token) {
                    case .ok(let data):
                        if let snapshot = self.parseCloudCodeModels(data, now: now) {
                            Self.log.info("Antigravity CloudCode: models from \(baseURL, privacy: .public)/fetchAvailableModels (\(snapshot.models.count, privacy: .public) model entries)")
                            merged = merge(merged, with: snapshot)
                            if let merged, hasBothPools(merged) { return merged }
                        } else {
                            Self.log.info("Antigravity CloudCode: \(baseURL, privacy: .public)/fetchAvailableModels returned unparseable or empty models (\(data.count, privacy: .public) bytes)")
                        }
                    case .authError:
                        sawAuthError = true
                    case .httpError, .transportError:
                        break
                    }
                }

                if let merged {
                    return merged
                }

                if sawAuthError {
                    throw UsageError.notConfigured("Antigravity auth expired")
                }

                throw UsageError.notConfigured("Unable to fetch Antigravity usage")
            }

            group.addTask {
                try await Task.sleep(nanoseconds: 15_000_000_000) // 15 second timeout
                throw TimeoutError()
            }

            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func cloudCodeCall(path: String, baseURL: String, token: AntigravityKeychainToken) async -> CloudCodeCallResult {
        guard let accessToken = token.accessToken, !accessToken.isEmpty,
              let url = URL(string: baseURL + path) else { return .transportError("missing token or URL") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        request.httpBody = "{}".data(using: .utf8)
        request.timeoutInterval = 8

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            Self.log.info("Antigravity CloudCode: \(baseURL, privacy: .public)\(path, privacy: .public) transport error: \(error.localizedDescription, privacy: .public)")
            return .transportError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            return .transportError("non-HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            Self.log.info("Antigravity CloudCode: \(baseURL, privacy: .public)\(path, privacy: .public) auth error HTTP \(http.statusCode, privacy: .public)")
            return .authError(http.statusCode)
        }
        if (200..<300).contains(http.statusCode) {
            return .ok(data)
        }
        Self.log.info("Antigravity CloudCode: \(baseURL, privacy: .public)\(path, privacy: .public) HTTP \(http.statusCode, privacy: .public)")
        return .httpError(http.statusCode)
    }

    func parseCloudCodeModels(_ data: Data, now: Date) -> UsageSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [String: Any] else { return nil }

        var configs: [AntigravityModelConfig] = []
        for (key, value) in models {
            guard let model = value as? [String: Any],
                  model["isInternal"] as? Bool != true,
                  let label = (model["displayName"] as? String) ?? (model["label"] as? String),
                  !label.trimmingCharacters(in: .whitespaces).isEmpty else { continue }

            let modelID = (model["model"] as? String) ?? key
            let quota = model["quotaInfo"] as? [String: Any]
            let remainingFraction = quota?["remainingFraction"] as? Double ?? 0
            let resetTime = Self.date(quota?["resetTime"])

            configs.append(AntigravityModelConfig(label: label, modelID: modelID, remainingFraction: remainingFraction, resetTime: resetTime))
        }

        guard !configs.isEmpty else { return nil }
        return buildSnapshot(from: configs, now: now)
    }

    private func buildSnapshot(from configs: [AntigravityModelConfig], now: Date) -> UsageSnapshot {
        var snapshot = UsageSnapshot()
        snapshot.lastUpdated = now

        // Pool into Gemini and non-Gemini (Claude)
        var hasGemini = false
        var geminiFraction: Double = 1
        var geminiReset: Date?
        var hasClaude = false
        var claudeFraction: Double = 1
        var claudeReset: Date?

        var models: [ModelUsage] = []

        for config in configs {
            let normalized = config.label
                .replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
                .lowercased()

            let isGemini = normalized.contains("gemini")
                || normalized.contains("neon")
                || normalized.contains("carbon")
                || normalized.contains("hydrogen")
                || normalized.contains("orchestrator")
            let pool = isGemini ? "gemini" : "claude"
            let fraction = max(0, min(1, config.remainingFraction))

            if pool == "gemini" {
                if !hasGemini || fraction < geminiFraction {
                    geminiFraction = fraction
                    geminiReset = config.resetTime
                }
                hasGemini = true
            } else {
                if !hasClaude || fraction < claudeFraction {
                    claudeFraction = fraction
                    claudeReset = config.resetTime
                }
                hasClaude = true
            }

            // Create model usage entry with pool info
            let usedPct = (1 - fraction) * 100
            models.append(ModelUsage(model: config.label, totals: UsageTotals(
                inputTokens: Int(usedPct),
                outputTokens: 0,
                costUSD: fraction,
                isPercentage: true
            ), pool: pool, resetsAt: config.resetTime))
        }

        // Emit pooled "Session" summary entries so NotchLLMUsageView renders gauges
        // even when RetrieveUserQuotaSummary is unavailable and we fell back to model configs.
        if hasGemini {
            let usedPct = (1 - geminiFraction) * 100
            models.insert(ModelUsage(model: "Session", totals: UsageTotals(
                inputTokens: Int(usedPct),
                outputTokens: 0,
                costUSD: geminiFraction,
                isPercentage: true
            ), pool: "gemini", resetsAt: geminiReset), at: 0)
            snapshot.sessionLimit = UsageLimit(used: usedPct, limit: 100, resetsAt: geminiReset)
        }
        if hasClaude {
            let usedPct = (1 - claudeFraction) * 100
            models.insert(ModelUsage(model: "Session", totals: UsageTotals(
                inputTokens: Int(usedPct),
                outputTokens: 0,
                costUSD: claudeFraction,
                isPercentage: true
            ), pool: "claude", resetsAt: claudeReset), at: 0)
            if snapshot.sessionLimit == nil {
                snapshot.sessionLimit = UsageLimit(used: usedPct, limit: 100, resetsAt: claudeReset)
            }
        }

        snapshot.models = models
        return snapshot
    }
}

private final class LocalhostTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           (host == "127.0.0.1" || host == "localhost"),
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

// MARK: - Supporting Types

struct AntigravityKeychainToken {
    let accessToken: String?
    let refreshToken: String?
    let expiry: Date?
}

struct AntigravityModelConfig {
    let label: String
    let modelID: String?
    let remainingFraction: Double
    let resetTime: Date?
}

private struct TimeoutError: Error {}