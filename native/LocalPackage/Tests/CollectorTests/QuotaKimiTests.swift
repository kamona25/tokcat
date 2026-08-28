import Foundation
import Testing

@testable import Collector

@Suite(.serialized) struct QuotaKimiTests {
    @Test func tileIsGatedOnKimiCodeCredentials() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokcat-kimi-cfg-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            unsetenv("KIMI_CODE_HOME")
            try? FileManager.default.removeItem(at: dir)
        }
        setenv("KIMI_CODE_HOME", dir.path, 1)
        #expect(!KimiQuotaProvider.isConfigured)
        let credentials = dir.appendingPathComponent("credentials/kimi-code.json")
        try FileManager.default.createDirectory(
            at: credentials.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: credentials)
        #expect(KimiQuotaProvider.isConfigured)
    }

    @Test func readsManagedOAuthAccessToken() throws {
        let value = JSONValue.parse("""
            {
                "access_token": "live-access",
                "refresh_token": "do-not-use",
                "expires_at": 1900000000000,
                "token_type": "Bearer"
            }
            """)!
        let credential = try KimiQuotaProvider.parseCredential(value)
        #expect(credential.accessToken == "live-access")
        #expect(credential.expiresAt == 1_900_000_000_000)
    }

    @Test func mapsWeeklyAndFiveHourWindows() throws {
        let value = JSONValue.parse("""
            {
                "usage": {
                    "used": "1",
                    "limit": "100",
                    "resetTime": "2026-09-04T09:28:18Z"
                },
                "limits": [
                    {
                        "window": {
                            "duration": 300,
                            "timeUnit": "TIME_UNIT_MINUTE"
                        },
                        "detail": {
                            "used": "4",
                            "limit": "100",
                            "resetTime": "2026-08-28T14:28:18Z"
                        }
                    }
                ]
            }
            """)!
        let now = try #require(QuotaDates.parse("2026-08-28T13:28:18Z"))
        let windows = try KimiQuotaProvider.parseUsageWindows(value, now: now)
        #expect(windows.count == 2)
        #expect(windows[0].label == "Weekly")
        #expect(windows[0].usedPercent == 1)
        #expect(windows[0].remainingPercent == 99)
        #expect(windows[1].label == "5h")
        #expect(windows[1].usedPercent == 4)
        #expect(windows[1].remainingPercent == 96)
        #expect(windows[1].resetText == "Resets in 1h")
    }

    @Test func mapsBoosterWalletBalanceToExtraUsageCredits() throws {
        let value = JSONValue.parse("""
            {
                "balance": {
                    "type": "BOOSTER",
                    "amount": "100000000",
                    "amountLeft": "75000000"
                },
                "monthlyChargeLimitEnabled": true,
                "monthlyChargeLimit": {"priceInCents": "2000", "currency": "USD"},
                "monthlyUsed": {"priceInCents": "500", "currency": "USD"}
            }
            """)!
        let credits = try #require(KimiQuotaProvider.parseBoosterCredits(value))
        #expect(credits.remaining == 0.75)
        #expect(!credits.unlimited)
    }
}
