import Foundation
import os

/// Talks to Antigravity.app's local `language_server` (CSRF + Connect-RPC).
enum AntigravityLanguageServer {
    struct Endpoint: Sendable {
        var baseURL: URL
        var csrf: String
    }

    /// Prefer the Antigravity app language server over the IDE; it exposes weekly + 5h groups.
    static func discover() -> Endpoint? {
        let servers = processes().filter(isAppServer)
        for server in servers {
            guard let csrf = csrfToken(pid: server.pid), !csrf.isEmpty else {
                Log.provider.debug("antigravity: pid \(server.pid) has no CSRF token")
                continue
            }
            let ports = listeningPorts(pid: server.pid)
            if let endpoint = firstLive(ports: ports, csrf: csrf) {
                return endpoint
            }
        }
        return nil
    }

    static func post(_ endpoint: Endpoint, method: String, body: Data = Data("{}".utf8)) async throws -> (Int, Data) {
        let url = endpoint.baseURL.appendingPathComponent(
            "exa.language_server_pb.LanguageServerService/\(method)"
        )
        let headers = [
            "Content-Type": "application/json",
            "Connect-Protocol-Version": "1",
            "X-Codeium-Csrf-Token": endpoint.csrf,
            "Accept": "application/json",
        ]
        if endpoint.baseURL.scheme?.lowercased() == "https" {
            return try await LocalTLS.post(url, headers: headers, body: body)
        }
        return try await HTTP.post(url, headers: headers, body: body)
    }

    private struct ProcessRow {
        var pid: Int32
        var command: String
    }

    private static func processes() -> [ProcessRow] {
        guard let text = run("/bin/ps", ["-ax", "-o", "pid=,command="]) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let split = trimmed.firstIndex(where: { $0.isWhitespace }) else { return nil }
            let pidText = trimmed[..<split]
            let command = trimmed[split...].trimmingCharacters(in: .whitespaces)
            guard let pid = Int32(pidText) else { return nil }
            return ProcessRow(pid: pid, command: command)
        }
    }

    private static func isAppServer(_ row: ProcessRow) -> Bool {
        let command = row.command
        let nameOK =
            command.contains("language_server")
            || command.contains("language-server")
        guard nameOK else { return false }
        if command.contains("antigravity-ide") || command.contains("Antigravity IDE") {
            return false
        }
        if command.contains("--app_data_dir antigravity-ide") {
            return false
        }
        return command.contains("--app_data_dir antigravity")
            || command.contains("/Antigravity.app/")
            || command.contains("/antigravity/")
    }

    private static func csrfToken(pid: Int32) -> String? {
        guard let text = run("/bin/ps", ["eww", "-p", "\(pid)"]) else { return nil }
        for key in ["ANTIGRAVITY_SERVER_CSRF_TOKEN", "CODEIUM_SERVER_CSRF_TOKEN"] {
            if let value = environmentValue(text, key: key) { return value }
        }
        return nil
    }

    private static func environmentValue(_ text: String, key: String) -> String? {
        let marker = "\(key)="
        guard let range = text.range(of: marker) else { return nil }
        let rest = text[range.upperBound...]
        let end = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    private static func listeningPorts(pid: Int32) -> [Int] {
        guard let text = run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", "\(pid)"]) else {
            return []
        }
        var ports: [Int] = []
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            // ... TCP 127.0.0.1:64351 (LISTEN)
            guard let match = line.range(of: #":(\d+)\s+\(LISTEN\)"#, options: .regularExpression) else {
                continue
            }
            let token = line[match]
            let digits = token.dropFirst().prefix { $0.isNumber }
            if let port = Int(digits), !ports.contains(port) {
                ports.append(port)
            }
        }
        return ports
    }

    private static func firstLive(ports: [Int], csrf: String) -> Endpoint? {
        // HTTP worked without a custom TLS trust policy; try it before HTTPS.
        let schemes = ["http", "https"]
        for port in ports {
            for scheme in schemes {
                guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)") else { continue }
                let endpoint = Endpoint(baseURL: url, csrf: csrf)
                if probe(endpoint) { return endpoint }
            }
        }
        return nil
    }

    private static func probe(_ endpoint: Endpoint) -> Bool {
        let url = endpoint.baseURL.appendingPathComponent(
            "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
        )
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(endpoint.csrf, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data("{}".utf8)
        let semaphore = DispatchSemaphore(value: 0)
        let ok = OSAllocatedUnfairLock(initialState: false)
        let session = endpoint.baseURL.scheme == "https" ? LocalTLS.session : URLSession.shared
        session.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200, let data, !data.isEmpty else { return }
            let parsed = (try? AntigravityProvider.parseQuota(data)) != nil
            ok.withLock { $0 = parsed }
        }.resume()
        _ = semaphore.wait(timeout: .now() + 2.5)
        return ok.withLock { $0 }
    }

    private static func run(_ launchPath: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        // Read while the child runs. A full pipe would stall `ps eww` / `lsof`.
        let collected = OSAllocatedUnfairLock(initialState: Data())
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            collected.withLock { $0.append(chunk) }
        }
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            Log.provider.notice("antigravity: \(launchPath) failed: \(Log.describe(error))")
            return nil
        }
        stdout.fileHandleForReading.readabilityHandler = nil
        let leftover = stdout.fileHandleForReading.readDataToEndOfFile()
        if !leftover.isEmpty {
            collected.withLock { $0.append(leftover) }
        }
        _ = stderr.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: collected.withLock { $0 }, encoding: .utf8)
    }
}

/// Accepts the language server's self-signed certificate for 127.0.0.1 only.
private enum LocalTLS {
    private final class TrustLocalhost: NSObject, URLSessionDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let host = challenge.protectionSpace.host
            guard
                challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                host == "127.0.0.1" || host == "localhost",
                let trust = challenge.protectionSpace.serverTrust
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: TrustLocalhost(), delegateQueue: nil)
    }()

    static func post(_ url: URL, headers: [String: String], body: Data) async throws -> (Int, Data) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.httpBody = body
        let label = HTTP.describe(request)
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if !(200..<300).contains(status) {
                Log.http.notice("\(label) → HTTP \(status)", detail: Log.snippet(data))
            }
            return (status, data)
        } catch {
            Log.http.notice("\(label) failed: \(Log.describe(error))")
            throw error
        }
    }
}

enum AntigravityProvider {
    static func fetch() async -> ProviderSnapshot {
        do {
            guard let endpoint = AntigravityLanguageServer.discover() else {
                throw ProviderFailure.http(-1, "打开 Antigravity 后读取额度")
            }
            let (status, data) = try await AntigravityLanguageServer.post(
                endpoint,
                method: "RetrieveUserQuotaSummary"
            )
            guard status == 200 else {
                let message =
                    status == 401
                    ? "Antigravity 本地服务拒绝访问"
                    : "Antigravity 用量请求失败"
                throw ProviderFailure.http(status, message)
            }
            let windows = try parseQuota(data)
            guard !windows.isEmpty else { throw ParseError.malformed }
            let plan = await planName(endpoint: endpoint)
            return ProviderSnapshot(
                id: "antigravity",
                name: "Antigravity",
                shortName: "Antigravity",
                plan: plan,
                windows: windows,
                note: nil,
                error: nil,
                isStale: false
            )
        } catch let error as ProviderFailure {
            return failed("antigravity", "Antigravity", "Antigravity", plan: nil, error)
        } catch is ParseError {
            return failed("antigravity", "Antigravity", "Antigravity", plan: nil, .malformed)
        } catch {
            return failed("antigravity", "Antigravity", "Antigravity", plan: nil, .http(-1, "Antigravity 请求失败"))
        }
    }

    static func parse(_ data: Data, plan: String?) throws -> ProviderSnapshot {
        let windows = try parseQuota(data)
        return ProviderSnapshot(
            id: "antigravity",
            name: "Antigravity",
            shortName: "Antigravity",
            plan: plan,
            windows: windows,
            note: nil,
            error: windows.isEmpty ? ProviderFailure.malformed.message : nil,
            isStale: false
        )
    }

    static func parseQuota(_ data: Data) throws -> [QuotaWindow] {
        let root = try JSONValue.object(from: data)
        let response = root["response"] as? [String: Any] ?? root
        guard let groups = response["groups"] as? [[String: Any]] else {
            throw ParseError.malformed
        }
        var windows: [QuotaWindow] = []
        for group in groups {
            let family = familyPrefix(groupName: JSONValue.string(group["displayName"]))
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            let ordered = buckets.sorted { lhs, rhs in
                windowRank(lhs) < windowRank(rhs)
            }
            for bucket in ordered {
                guard let fraction = remainingFraction(bucket) else { continue }
                let used = min(100, max(0, (1 - fraction) * 100))
                let bucketID = JSONValue.string(bucket["bucketId"]) ?? "\(family)-\(windows.count)"
                let label = windowLabel(family: family, bucket: bucket)
                windows.append(QuotaWindow(
                    id: "antigravity-\(bucketID)",
                    label: label,
                    usedPercent: used,
                    resetsAt: JSONValue.date(bucket["resetTime"])
                ))
            }
        }
        if windows.isEmpty { throw ParseError.malformed }
        return windows
    }

    static func parsePlan(_ data: Data) -> String? {
        guard let root = try? JSONValue.object(from: data) else { return nil }
        let status = root["userStatus"] as? [String: Any] ?? root
        let planStatus = status["planStatus"] as? [String: Any]
        let planInfo = planStatus?["planInfo"] as? [String: Any]
        let candidates: [String?] = [
            JSONValue.string(planInfo?["planName"]),
            JSONValue.string(planInfo?["teamsTier"]),
            JSONValue.string(status["planName"]),
            JSONValue.string(root["planName"]),
        ]
        for raw in candidates {
            if let name = planName(raw) { return name }
        }
        return nil
    }

    static func planName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if key.isEmpty { return nil }
        if key.contains("ultra") {
            if key.contains("20") { return "Ultra 20x" }
            if key.contains("5") { return "Ultra 5x" }
            return "Ultra"
        }
        if key.contains("plus") { return "Plus" }
        if key.contains("pro") { return "Pro" }
        if key.contains("free") || key.contains("starter") || key.contains("individual") {
            return "Free"
        }
        if key.hasPrefix("teams_tier_") {
            return planName(String(key.dropFirst("teams_tier_".count)))
        }
        return raw.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func planName(endpoint: AntigravityLanguageServer.Endpoint) async -> String? {
        guard
            let (status, data) = try? await AntigravityLanguageServer.post(endpoint, method: "GetUserStatus"),
            status == 200
        else { return nil }
        return parsePlan(data)
    }

    private static func remainingFraction(_ bucket: [String: Any]) -> Double? {
        if let direct = JSONValue.number(bucket["remainingFraction"]) { return direct }
        if let remaining = bucket["remaining"] as? [String: Any] {
            return JSONValue.number(remaining["remainingFraction"])
        }
        return nil
    }

    private static func familyPrefix(groupName: String?) -> String {
        let name = (groupName ?? "").lowercased()
        if name.contains("gemini") { return "gemini" }
        if name.contains("claude") || name.contains("gpt") || name.contains("third") {
            return "3p"
        }
        return "group"
    }

    private static func windowRank(_ bucket: [String: Any]) -> Int {
        let window = (JSONValue.string(bucket["window"]) ?? "").lowercased()
        let id = (JSONValue.string(bucket["bucketId"]) ?? "").lowercased()
        if window.contains("5") || id.contains("5h") || id.contains("five") { return 0 }
        if window.contains("week") || id.contains("week") { return 1 }
        return 2
    }

    private static func windowLabel(family: String, bucket: [String: Any]) -> String {
        let window = (JSONValue.string(bucket["window"]) ?? "").lowercased()
        let id = (JSONValue.string(bucket["bucketId"]) ?? "").lowercased()
        let span: String
        if window.contains("5") || id.contains("5h") || id.contains("five") {
            span = "5 小时"
        } else if window.contains("week") || id.contains("week") {
            span = "每周"
        } else if let display = JSONValue.string(bucket["displayName"]) {
            span = display
        } else {
            span = "额度"
        }
        switch family {
        case "gemini": return "Gemini \(span)"
        case "3p": return "第三方 \(span)"
        default: return span
        }
    }
}
