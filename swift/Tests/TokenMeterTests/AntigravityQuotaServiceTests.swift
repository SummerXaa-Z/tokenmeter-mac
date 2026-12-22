import XCTest
import UserNotifications
@testable import TokenMeter

final class AntigravityQuotaServiceTests: XCTestCase {
    private struct StubRunner: AntigravityQuotaCommandRunning {
        let handler: @Sendable ([String], TimeInterval) async throws -> Data
        func run(arguments: [String], timeout: TimeInterval) async throws -> Data {
            try await handler(arguments, timeout)
        }
    }

    func testParsesMultiGroupQuotaAndMapsToSortedSubscriptionSnapshot() async throws {
        let payload = #"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "description": "Account quota summary",
              "groups": [
                {
                  "name": "Gemini Models",
                  "description": "Gemini 4 models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.42,
                      "reset_time": "2026-12-28T12:00:00Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.08,
                      "reset_time": "2026-12-22T15:00:00Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 1
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 1
                    }
                  ]
                }
              ]
            }
          }
        }
        """#
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z"))
        let runner = StubRunner { args, _ in
            XCTAssertEqual(args, ["usage", "--json"])
            return Data(payload.utf8)
        }

        let quota = try await AntigravityQuotaService.load(runner: runner, now: { now })
        XCTAssertEqual(quota.groups.count, 2)
        XCTAssertTrue(quota.hasBuckets)

        let snapshot = SubscriptionQuotaSnapshot(antigravity: quota, now: now)
        XCTAssertEqual(snapshot.groups.count, 2)

        let geminiGroup = snapshot.groups[0]
        XCTAssertEqual(geminiGroup.source, .antigravity)
        XCTAssertEqual(geminiGroup.title, "Antigravity")
        XCTAssertEqual(geminiGroup.subtitle, "Gemini Models")
        // 短窗 5 小时应排在周窗前，与 Codex/Kimi/方舟保持一致
        XCTAssertEqual(geminiGroup.periods.map(\.label), ["5小时", "周"])
        XCTAssertEqual(try XCTUnwrap(geminiGroup.periods[0].remainingPercent), 8.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(geminiGroup.periods[1].remainingPercent), 42.0, accuracy: 0.01)
        XCTAssertNotNil(geminiGroup.periods[1].windowStart)

        let partnerGroup = snapshot.groups[1]
        XCTAssertEqual(partnerGroup.subtitle, "Claude and GPT models")
        XCTAssertEqual(partnerGroup.periods.map(\.label), ["5小时", "周"])
        XCTAssertEqual(try XCTUnwrap(partnerGroup.periods[0].remainingPercent), 100.0, accuracy: 0.01)
        XCTAssertNil(partnerGroup.periods[0].resetAt)
        XCTAssertFalse(partnerGroup.periods[0].isExpired)

        // 最坏剩余百分比与通知路由
        let worst = try XCTUnwrap(SubscriptionQuotaAlert.antigravityWorstRemainingPercent(quota, now: now))
        XCTAssertEqual(worst, 8.0, accuracy: 0.01)
        XCTAssertTrue(SubscriptionQuotaAlert.shouldNotify(remainingPercent: worst))
        XCTAssertEqual(Notifier.threadIdentifier(for: "antigravity.quota.low"), "quota.alert")
        XCTAssertEqual(
            Notifier.openTarget(
                identifier: "antigravity.quota.low",
                actionIdentifier: UNNotificationDefaultActionIdentifier
            ),
            .dashboard
        )
    }

    func testEmptyGroupsWorkspaceSummaryDoesNotInventConsumerTimers() throws {
        let payload = #"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "description": "Workspace AI Credits",
              "groups": []
            }
          }
        }
        """#
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z"))
        let quota = try AntigravityQuotaService.parseSnapshot(Data(payload.utf8), fetchedAt: now)
        XCTAssertFalse(quota.hasBuckets)
        let snapshot = SubscriptionQuotaSnapshot(antigravity: quota, now: now)
        XCTAssertEqual(snapshot.groups.count, 1)
        XCTAssertTrue(snapshot.groups[0].periods.isEmpty)
        XCTAssertNil(SubscriptionQuotaAlert.antigravityWorstRemainingPercent(quota, now: now))
    }

    func testClassifiesLoginAndAPIKeyErrorsWithoutLeakingRawText() {
        let notLoggedIn = #"{"status":"ERROR","error":"Not logged in. Please run agy login."}"#
        XCTAssertThrowsError(try AntigravityQuotaService.parseSnapshot(Data(notLoggedIn.utf8))) { err in
            XCTAssertEqual(err as? AntigravityQuotaError, .notLoggedIn)
        }

        let byok = #"{"status":"ERROR","response":"Usage is not available with a personal GEMINI_API_KEY"}"#
        XCTAssertThrowsError(try AntigravityQuotaService.parseSnapshot(Data(byok.utf8))) { err in
            XCTAssertEqual(err as? AntigravityQuotaError, .unsupportedAccount)
        }

        XCTAssertThrowsError(try AntigravityQuotaService.parseSnapshot(Data("not-json".utf8))) { err in
            XCTAssertEqual(err as? AntigravityQuotaError, .decodeFailed)
        }
    }

    func testSanitizedEnvironmentStripsAPIKeysAndIncludesLocalBin() {
        let home = URL(fileURLWithPath: "/Users/example")
        let env = AntigravityCLIProcessRunner.sanitizedEnvironment(
            processEnvironment: [
                "HOME": "/ignored",
                "GEMINI_API_KEY": "secret-gemini-key",
                "ANTHROPIC_API_KEY": "secret-anthropic-key",
                "HTTPS_PROXY": "http://127.0.0.1:7890",
            ],
            home: home
        )
        XCTAssertNil(env["GEMINI_API_KEY"])
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        XCTAssertEqual(env["HTTPS_PROXY"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["HOME"], "/Users/example")
        XCTAssertTrue(env["PATH"]?.contains("/Users/example/.local/bin") == true)
    }

    func testLastGoodRetentionOnlyAppliesToTransientErrorsWithinTTL() {
        let now = Date()
        let fresh = now.addingTimeInterval(-120)
        let expired = now.addingTimeInterval(-AppState.antigravityQuotaLastGoodTTL - 5)

        XCTAssertTrue(AppState.shouldKeepAntigravityQuotaLastGood(error: .timedOut, succeededAt: fresh, now: now))
        XCTAssertTrue(AppState.shouldKeepAntigravityQuotaLastGood(error: .launchFailed, succeededAt: fresh, now: now))
        XCTAssertFalse(AppState.shouldKeepAntigravityQuotaLastGood(error: .timedOut, succeededAt: expired, now: now))
        XCTAssertFalse(AppState.shouldKeepAntigravityQuotaLastGood(error: .notLoggedIn, succeededAt: fresh, now: now))
        XCTAssertFalse(AppState.shouldKeepAntigravityQuotaLastGood(error: .cliNotFound, succeededAt: fresh, now: now))
    }
}
