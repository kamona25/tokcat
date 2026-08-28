import DataSource
import Foundation

// Port of agent_usage::run() (:293-312).
//
// Each provider is gated by its own isConfigured check: unconfigured agents
// are omitted from the payload entirely (no tile), while configured-but-
// broken ones surface an error snapshot. Output order is fixed (codex,
// claude, grok, cursor, kimi); Kimi is the native-only extension.
//
// The Rust version awaits its providers sequentially; here all providers run
// concurrently (per the QuotaStore contract) — the payload is identical
// because each snapshot is independent and the order is reassembled below.
public enum AgentQuota {
    public static func run() async -> AgentUsagePayload {
        let generatedAt = QuotaDates.rfc3339Millis(Date())

        async let codex: AgentUsageSnapshot? = CodexQuotaProvider.isConfigured
            ? CodexQuotaProvider.fetch() : nil
        async let claude: AgentUsageSnapshot? = ClaudeQuotaProvider.isConfigured
            ? ClaudeQuotaProvider.fetch() : nil
        async let grok: AgentUsageSnapshot? = GrokQuotaProvider.isConfigured
            ? GrokQuotaProvider.fetch() : nil
        async let cursor: AgentUsageSnapshot? = CursorQuotaProvider.isConfigured
            ? CursorQuotaProvider.fetch() : nil
        async let kimi: AgentUsageSnapshot? = KimiQuotaProvider.isConfigured
            ? KimiQuotaProvider.fetch() : nil

        let agents = await [codex, claude, grok, cursor, kimi].compactMap { $0 }
        return AgentUsagePayload(generatedAt: generatedAt, agents: agents)
    }
}
