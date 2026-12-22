import XCTest
@testable import TokenMeter

final class AntigravityUsageTests: XCTestCase {
    private var fixedNow: Date {
        get throws {
            try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z"))
        }
    }

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func writeTranscript(
        root: URL,
        conversationID: String,
        lines: [String],
        mtime: Date? = nil
    ) throws -> URL {
        let dir = root
            .appendingPathComponent(conversationID, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("transcript.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        if let mtime {
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: file.path)
        }
        return file
    }

    func testParsesPerTurnTokensCheckpointsDedupAndDualRoots() throws {
        let now = try fixedNow
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appRoot = tmp.appendingPathComponent("app-brain", isDirectory: true)
        let cliRoot = tmp.appendingPathComponent("cli-brain", isDirectory: true)

        // App 目录中的会话：含正常轮次、同 step_index 更新覆盖、RUNNING 未完成步、CHECKPOINT 压缩步、零 Token 用户输入、脏行
        _ = try writeTranscript(
            root: appRoot,
            conversationID: "conv-shared",
            lines: [
                #"{"step_index":0,"type":"USER_INPUT","status":"DONE","created_at":"2026-12-22T09:00:00Z","content":"secret prompt must be ignored"}"#,
                #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-22T09:05:00Z","model":"gemini-4-neon-xhigh","input_tokens":10000,"cache_read_tokens":20000,"output_tokens":500}"#,
                #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-22T09:05:00Z","model":"gemini-4-neon-xhigh","input_tokens":12000,"cache_read_tokens":20000,"output_tokens":600}"#,
                #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"RUNNING","created_at":"2026-12-22T09:06:00Z","model":"gemini-4-neon-xhigh","input_tokens":99999,"output_tokens":999}"#,
                #"{"step_index":3,"type":"CHECKPOINT","status":"DONE","created_at":"2026-12-22T10:15:00Z","input_tokens":3000,"cache_read_tokens":40000,"output_tokens":1000}"#,
                #"{broken trailing json"#,
            ],
            mtime: now.addingTimeInterval(-300)
        )

        // CLI 目录出现同一 conversation_id 的旧副本（step_index=1 旧值不应覆盖 App 较新副本）+ 一个独立 CLI 会话
        _ = try writeTranscript(
            root: cliRoot,
            conversationID: "conv-shared",
            lines: [
                #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-22T09:05:00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":10000,"output_tokens":100}"#,
            ],
            mtime: now.addingTimeInterval(-600)
        )
        _ = try writeTranscript(
            root: cliRoot,
            conversationID: "conv-cli-only",
            lines: [
                #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-21T14:30:00Z","model":"gemini-4-hydrogen-medium","input_tokens":4000,"cache_read_tokens":0,"output_tokens":400}"#,
            ],
            mtime: now.addingTimeInterval(-3600)
        )

        let result = try AntigravityUsage.load(
            roots: [appRoot, cliRoot],
            now: now,
            windowDays: 7,
            calendar: utcCalendar
        )

        let today = try XCTUnwrap(result.day(on: "2026-12-22"))
        // step 1 (12000 + 20000 + 600 = 32600) + step 3 checkpoint (3000 + 40000 + 1000 = 44000) = 76600
        XCTAssertEqual(today.inputTokens, 15_000)
        XCTAssertEqual(today.cachedInputTokens, 60_000)
        XCTAssertEqual(today.outputTokens, 1_600)
        XCTAssertEqual(today.totalTokens, 76_600)
        XCTAssertEqual(today.messageCount, 2)
        XCTAssertEqual(today.sessionCount, 1)
        XCTAssertEqual(try XCTUnwrap(today.cacheHitRate), 80.0, accuracy: 0.01)

        let yesterday = try XCTUnwrap(result.day(on: "2026-12-21"))
        XCTAssertEqual(yesterday.totalTokens, 4_400)
        XCTAssertEqual(yesterday.sessionCount, 1)

        XCTAssertEqual(result.weekTotal, 81_000)
        XCTAssertEqual(result.weekMessages, 3)
        XCTAssertEqual(result.weekSessions, 2)

        // 小时图（UTC 09:05 -> 32600, 10:15 -> 44000）
        let hours = try XCTUnwrap(result.hourlyTokens(on: "2026-12-22"))
        XCTAssertEqual(hours[9], 32_600)
        XCTAssertEqual(hours[10], 44_000)
        XCTAssertEqual(hours[11], 0)

        // 模型分布：CHECKPOINT 无 model 归为 compaction，不猜测模型名
        XCTAssertEqual(result.models.map(\.model), ["compaction", "gemini-4-neon-xhigh", "gemini-4-hydrogen-medium"])

        // 接入 LocalUsageActivity：Antigravity 自有模型缺公开参考价时绝不当零
        let activity = LocalUsageActivity.build(
            enabledSources: [.antigravity],
            antigravity: result,
            range: .week,
            todayKey: "2026-12-22"
        )
        XCTAssertEqual(activity.items.count, 3)
        XCTAssertNil(activity.costSummary.pricedTotal)
        XCTAssertEqual(LocalUsageActivity.summaryCostText(activity.costSummary), "缺价")
    }

    func testOver200TurnsKeepsFullTotalsAndBoundsRecentActivityWithTotalCount() throws {
        let now = try fixedNow
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-cap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var lines: [String] = []
        let iso = ISO8601DateFormatter()
        for idx in 1...230 {
            let ts = iso.string(from: now.addingTimeInterval(Double(-idx * 60)))
            lines.append(#"{"step_index":\#(idx),"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts)","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":200,"output_tokens":50}"#)
        }
        _ = try writeTranscript(root: tmp, conversationID: "conv-long", lines: lines, mtime: now)

        let result = try AntigravityUsage.load(
            brainRoot: tmp,
            now: now,
            windowDays: 7,
            calendar: utcCalendar
        )
        XCTAssertEqual(result.weekMessages, 230)
        XCTAssertEqual(result.weekTotal, 230 * 350)
        XCTAssertEqual(result.recentEvents.count, LocalUsageActivity.perSourceLimit)
        XCTAssertEqual(result.recentEventsTotalCount, 230)

        let activity = LocalUsageActivity.build(
            enabledSources: [.antigravity],
            antigravity: result,
            range: .day,
            todayKey: "2026-12-22"
        )
        XCTAssertTrue(activity.isPartialSample)
        XCTAssertEqual(activity.truncatedSources.first?.source, .antigravity)
        XCTAssertEqual(activity.truncatedSources.first?.retainedCount, 200)
        XCTAssertEqual(activity.truncatedSources.first?.totalCount, 230)
    }

    func testMissingRootsThrowsDataUnavailable() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-missing-\(UUID().uuidString)", isDirectory: true)
        XCTAssertThrowsError(try AntigravityUsage.load(roots: [missing])) { error in
            XCTAssertEqual(error as? AntigravityUsageError, .dataUnavailable)
        }
    }
}
