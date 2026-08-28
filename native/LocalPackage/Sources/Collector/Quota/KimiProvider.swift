import DataSource
import Foundation

private let kimiUsageURL = "https://api.kimi.com/coding/v1/usages"

/// Live Kimi Code subscription quota from the managed OAuth credentials used
/// by the official Kimi Code CLI.
enum KimiQuotaProvider {
    struct Credential: Sendable, Equatable {
        let accessToken: String
        let expiresAt: Int64?
    }

    static var isConfigured: Bool {
        FileManager.default.fileExists(atPath: credentialsPath.path)
    }

    static var kimiCodeHome: URL {
        if let configured = ProcessInfo.processInfo.environment["KIMI_CODE_HOME"],
           !configured.isEmpty {
            return URL(fileURLWithPath: configured)
        }
        if let home = quotaHomeDirectory() {
            return URL(fileURLWithPath: home).appendingPathComponent(".kimi-code")
        }
        return URL(fileURLWithPath: ".kimi-code")
    }

    static var credentialsPath: URL {
        kimiCodeHome.appendingPathComponent("credentials/kimi-code.json")
    }

    static func fetch() async -> AgentUsageSnapshot {
        do {
            return try await fetchInner()
        } catch {
            return AgentUsageSnapshot(
                clientId: "kimi", source: "oauth",
                updatedAt: QuotaDates.rfc3339Millis(Date()),
                identity: nil, windows: [], credits: nil,
                error: "\(error)")
        }
    }

    static func fetchInner() async throws -> AgentUsageSnapshot {
        let credential = try loadCredential()
        var request = URLRequest(url: URL(string: kimiUsageURL)!)
        request.timeoutInterval = 30
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tokcat", forHTTPHeaderField: "User-Agent")

        let status: Int
        let body: Data
        do {
            (status, body) = try await QuotaHTTP.send(request)
        } catch {
            throw QuotaError("Kimi Code 额度请求失败：\(error.localizedDescription)")
        }
        switch status {
        case 401, 403:
            throw QuotaError(
                "Kimi Code 登录已过期或被拒绝，请运行 `kimi login` 重新登录。")
        case 429:
            throw QuotaError("Kimi Code 额度接口请求过于频繁，请稍后刷新。")
        case 200..<300:
            break
        default:
            throw QuotaError("Kimi Code 额度接口返回 HTTP \(status)。")
        }
        guard let value = JSONValue.parse(body) else {
            throw QuotaError("无法解析 Kimi Code 额度响应：JSON 无效")
        }
        let now = Date()
        return AgentUsageSnapshot(
            clientId: "kimi", source: "oauth",
            updatedAt: QuotaDates.rfc3339Millis(now),
            identity: AgentIdentity(email: nil, plan: "Kimi Code"),
            windows: try parseUsageWindows(value, now: now),
            credits: value["boosterWallet"].flatMap(parseBoosterCredits),
            error: nil)
    }

    static func loadCredential() throws -> Credential {
        let data: Data
        do {
            data = try Data(contentsOf: credentialsPath)
        } catch {
            throw QuotaError("读取 Kimi Code 登录凭证失败：\(error.localizedDescription)")
        }
        guard let value = JSONValue.parse(data) else {
            throw QuotaError("Kimi Code 登录凭证不是有效的 JSON")
        }
        return try parseCredential(value)
    }

    static func parseCredential(_ value: JSONValue) throws -> Credential {
        guard value.asObject != nil,
              let token = value["access_token"]?.asString?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            throw QuotaError("Kimi Code 登录凭证缺少访问令牌")
        }
        return Credential(accessToken: token, expiresAt: value["expires_at"]?.asInt64)
    }

    static func parseUsageWindows(_ value: JSONValue, now: Date) throws -> [UsageWindow] {
        guard value.asObject != nil else {
            throw QuotaError("Kimi Code 额度响应格式不正确")
        }
        var windows: [UsageWindow] = []
        if let usage = value["usage"] {
            if let window = parseWindow(usage, label: "Weekly", now: now) {
                windows.append(window)
            }
        }
        for (index, item) in (value["limits"]?.asArray ?? []).enumerated() {
            let detail = item["detail"] ?? item
            let label = kimiWindowLabel(item["window"], index: index)
            if let window = parseWindow(detail, label: label, now: now) {
                windows.append(window)
            }
        }
        if windows.isEmpty {
            throw QuotaError("Kimi Code 额度响应中没有可用的额度周期")
        }
        return windows
    }

    /// Kimi stores wallet amounts as fixed-point values where 1,000,000
    /// units equal one cent. `CreditsSnapshot.remaining` uses major currency
    /// units, so the divisor is 100,000,000.
    static func parseBoosterCredits(_ value: JSONValue) -> CreditsSnapshot? {
        guard value["balance"]?["type"]?.asString == "BOOSTER",
              let total = number(value["balance"]?["amount"]),
              total > 0
        else { return nil }
        let amountLeft = max(number(value["balance"]?["amountLeft"]) ?? 0, 0)
        return CreditsSnapshot(remaining: amountLeft / 100_000_000, unlimited: false)
    }

    private static func parseWindow(
        _ value: JSONValue, label: String, now: Date
    ) -> UsageWindow? {
        guard let limit = number(value["limit"] ?? value["limit_amount"]), limit > 0 else {
            return nil
        }
        let used: Double
        if let direct = number(value["used"] ?? value["used_amount"]) {
            used = direct
        } else if let remaining = number(value["remaining"]) {
            used = limit - remaining
        } else {
            return nil
        }
        let usedPercent = min(100, max(0, used / limit * 100))
        let resetValue = value["resetTime"]?.asString
            ?? value["reset_at"]?.asString
            ?? value["reset_time"]?.asString
        let reset = resetValue.flatMap(QuotaDates.parse)
        return UsageWindow(
            label: label,
            usedPercent: usedPercent,
            remainingPercent: max(0, 100 - usedPercent),
            resetsAt: reset.map(QuotaDates.rfc3339Seconds),
            resetText: reset.map { quotaResetText(reset: $0, now: now) })
    }

    private static func number(_ value: JSONValue?) -> Double? {
        value?.asDouble ?? value?.asString.flatMap(Double.init)
    }

    private static func kimiWindowLabel(_ value: JSONValue?, index: Int) -> String {
        guard let duration = number(value?["duration"]).map(Int.init) else {
            return "Limit \(index + 1)"
        }
        let unit = value?["timeUnit"]?.asString
            ?? value?["time_unit"]?.asString
            ?? ""
        let upper = unit.uppercased()
        if upper.contains("MINUTE") {
            return duration >= 60 && duration % 60 == 0
                ? "\(duration / 60)h" : "\(duration)m"
        }
        if upper.contains("HOUR") { return "\(duration)h" }
        if upper.contains("DAY") { return "\(duration)d" }
        if upper.contains("MONTH") { return "\(duration)mo" }
        return "Limit \(index + 1)"
    }
}
