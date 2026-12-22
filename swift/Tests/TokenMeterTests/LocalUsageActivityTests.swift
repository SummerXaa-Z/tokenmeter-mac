import Foundation
import SQLite3
import SwiftUI
import XCTest
@testable import TokenMeter

final class LocalUsageActivityTests: XCTestCase {
    private let todayKey = "2026-10-03"

    private var fixedNow: Date {
        get throws {
            try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-03T12:00:00Z"))
        }
    }

    private var utcCalendar: Calendar {
        get throws {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
            return calendar
        }
    }

    func testBoundedLimitsCountOrdersDeterministicallyAndStripsRawIDs() throws {
        let now = try fixedNow
        var raw: [LocalUsageActivityItem] = []
        for index in 0..<230 {
            raw.append(LocalUsageActivityItem(
                id: "file:/Users/private-secret/session-\(index).jsonl|\(index)",
                source: .claude,
                granularity: .request,
                timestamp: now.addingTimeInterval(Double(-index * 10)),
                usageDate: todayKey,
                model: "opus-5-5",
                upstreamProvider: "  ",
                tally: .init(input: 100 + index),
                nativeEstimatedCostUSD: nil
            ))
        }
        // 零 Token 记录应被过滤
        raw.append(LocalUsageActivityItem(
            id: "zero",
            source: .claude,
            granularity: .request,
            timestamp: now.addingTimeInterval(60),
            usageDate: todayKey,
            model: "opus-5-5",
            upstreamProvider: nil,
            tally: .init(),
            nativeEstimatedCostUSD: nil
        ))

        let bounded = LocalUsageActivity.bounded(raw)
        XCTAssertEqual(bounded.count, LocalUsageActivity.perSourceLimit)
        XCTAssertEqual(bounded.first?.tally.input, 100)
        XCTAssertEqual(bounded.last?.tally.input, 299)
        XCTAssertTrue(bounded.allSatisfy { !$0.id.contains("private-secret") && !$0.id.contains("/") })
        XCTAssertTrue(bounded.allSatisfy { $0.upstreamProvider == nil })
        XCTAssertEqual(Set(bounded.map(\.id)).count, bounded.count)
    }

    func testCascadingFiltersSourceProviderModelAndResetsInvalidSelection() throws {
        let now = try fixedNow
        let claude = ClaudeUsageResult(
            days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .claude, granularity: .request,
                      timestamp: now.addingTimeInterval(-60), usageDate: todayKey,
                      model: "opus-5-5", upstreamProvider: nil,
                      tally: .init(input: 1_000, cached: 3_000, output: 500),
                      nativeEstimatedCostUSD: nil),
            ])
        )
        let codex = CodexUsageResult(
            rateLimits: nil, allRateLimits: [], days: [], models: [], projects: [],
            todayHours: [], skills: [],
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .codex, granularity: .eventDelta,
                      timestamp: now.addingTimeInterval(-120), usageDate: todayKey,
                      model: "gpt-5.4 (xhigh)", upstreamProvider: nil,
                      tally: .init(input: 2_000, output: 400),
                      nativeEstimatedCostUSD: nil),
            ])
        )
        let openCode = OpenCodeUsageResult(
            days: [], models: [], todayHours: [],
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .opencode, granularity: .request,
                      timestamp: now.addingTimeInterval(-180), usageDate: todayKey,
                      model: "openai/gpt-5", upstreamProvider: "openai",
                      tally: .init(input: 500, output: 100),
                      nativeEstimatedCostUSD: 0.01),
                .init(id: "", source: .opencode, granularity: .request,
                      timestamp: now.addingTimeInterval(-240), usageDate: todayKey,
                      model: "anthropic/claude-sonnet-5", upstreamProvider: "anthropic",
                      tally: .init(input: 700, output: 200),
                      nativeEstimatedCostUSD: nil),
            ])
        )

        // 全量：上游供应商只来自 OpenCode 显式字段，不猜测 Claude/Codex 供应商
        let all = LocalUsageActivity.build(
            enabledSources: [.claude, .codex, .opencode],
            claude: claude, codex: codex, openCode: openCode,
            range: .week, todayKey: todayKey
        )
        XCTAssertEqual(all.availableSources, [.claude, .codex, .opencode])
        XCTAssertEqual(all.availableUpstreamProviders, ["anthropic", "openai"])
        XCTAssertEqual(all.requestCount, 3)
        XCTAssertEqual(all.eventDeltaCount, 1)
        XCTAssertEqual(all.countSummaryText, "3 请求 · 1 事件增量")

        // OpenCode + openai 级联收窄模型列表
        let openAI = LocalUsageActivity.build(
            enabledSources: [.claude, .codex, .opencode],
            claude: claude, codex: codex, openCode: openCode,
            filter: .init(source: .opencode, upstreamProvider: "openai", model: nil),
            range: .week, todayKey: todayKey
        )
        XCTAssertEqual(openAI.availableModels, ["openai/gpt-5"])
        XCTAssertEqual(openAI.items.count, 1)
        XCTAssertEqual(openAI.totalTokens, 600)

        // 切到无供应商字段的 Claude 时，旧的 upstreamProvider 和 model 自动清空
        let switched = LocalUsageActivity.build(
            enabledSources: [.claude, .codex, .opencode],
            claude: claude, codex: codex, openCode: openCode,
            filter: .init(source: .claude, upstreamProvider: "openai", model: "openai/gpt-5"),
            range: .week, todayKey: todayKey
        )
        XCTAssertEqual(switched.filter.source, .claude)
        XCTAssertNil(switched.filter.upstreamProvider)
        XCTAssertNil(switched.filter.model)
        XCTAssertTrue(switched.availableUpstreamProviders.isEmpty)
        XCTAssertEqual(switched.items.map(\.model), ["opus-5-5"])
        XCTAssertEqual(try XCTUnwrap(switched.cacheHitRate), 0.75, accuracy: 1e-9)
    }

    func testAggregateOnlyAndNonAuthoritativeSourcesAreExplicitlyReported() throws {
        let now = try fixedNow
        let failedCodex = CodexUsageResult(
            rateLimits: nil, allRateLimits: [], days: [], models: [], projects: [],
            todayHours: [], skills: [], readError: "本地会话文件读取失败",
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .codex, granularity: .eventDelta,
                      timestamp: now, usageDate: todayKey, model: "gpt-5.4",
                      upstreamProvider: nil, tally: .init(input: 999),
                      nativeEstimatedCostUSD: nil),
            ])
        )
        let snapshot = LocalUsageActivity.build(
            enabledSources: [.deepseek, .claude, .codex, .copilot, .qwen, .cursor],
            codex: failedCodex,
            range: .day, todayKey: todayKey
        )

        XCTAssertTrue(snapshot.items.isEmpty)
        XCTAssertEqual(snapshot.nonAuthoritativeSources, [.codex])
        XCTAssertEqual(snapshot.aggregateOnlySources, [.copilot, .qwen, .cursor])
        XCTAssertFalse(snapshot.aggregateOnlySources.contains(.deepseek))
    }

    func testUnknownPriceNeverBecomesZeroWhileKnownFreeAndTinyPaidAreDistinguished() throws {
        let now = try fixedNow
        let estimator = APICostEstimator(snapshots: [
            .init(model: "free-model", aliases: [], effectiveFrom: "2026-01-01",
                  currency: "USD",
                  perMillion: .init(newInput: 0, cachedInput: 0, cacheCreation: 0, output: 0, reasoningOutput: nil)),
            .init(model: "paid-model", aliases: [], effectiveFrom: "2026-01-01",
                  currency: "USD",
                  perMillion: .init(newInput: 1, cachedInput: 0.1, cacheCreation: 1, output: 2, reasoningOutput: nil)),
            .init(model: "eur-model", aliases: [], effectiveFrom: "2026-01-01",
                  currency: "EUR",
                  perMillion: .init(newInput: 1, cachedInput: 0.1, cacheCreation: 1, output: 2, reasoningOutput: nil)),
        ])

        func item(_ model: String, input: Int) -> LocalUsageActivityItem {
            LocalUsageActivityItem(
                id: model, source: .claude, granularity: .request,
                timestamp: now, usageDate: todayKey, model: model,
                upstreamProvider: nil, tally: .init(input: input),
                nativeEstimatedCostUSD: nil)
        }

        let freeCost = LocalUsageActivity.referenceCost(for: item("free-model", input: 1_000_000), estimator: estimator, conversionRates: [:])
        XCTAssertEqual(freeCost, .priced(usd: 0, isKnownZero: true))
        XCTAssertEqual(LocalUsageActivity.costDisplayText(freeCost), "$0.00（已知零价）")
        XCTAssertEqual(LocalUsageActivity.compactCostText(freeCost), "$0.00")

        let tinyPaid = LocalUsageActivity.referenceCost(for: item("paid-model", input: 100), estimator: estimator, conversionRates: [:])
        XCTAssertEqual(LocalUsageActivity.compactCostText(tinyPaid), "<$0.01")
        XCTAssertEqual(LocalUsageActivity.nativeEstimatedCostText(0.001), "<$0.01")
        XCTAssertEqual(LocalUsageActivity.nativeEstimatedCostText(0), "$0.00")
        XCTAssertEqual(LocalUsageActivity.nativeEstimatedCostText(0.17), "$0.17")

        let unknownCost = LocalUsageActivity.referenceCost(for: item("private-model", input: 1_000_000), estimator: estimator, conversionRates: [:])
        XCTAssertEqual(unknownCost, .unpriced)
        XCTAssertEqual(LocalUsageActivity.compactCostText(unknownCost), "缺价")

        let unconvertible = LocalUsageActivity.referenceCost(for: item("eur-model", input: 1_000_000), estimator: estimator, conversionRates: [:])
        XCTAssertEqual(unconvertible, .unpriced)

        let unpricedOnly = LocalUsageActivity.build(
            enabledSources: [.claude],
            claude: ClaudeUsageResult(
                days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
                recentEvents: [item("private-model", input: 1_000_000)]),
            range: .day, todayKey: todayKey, estimator: estimator, conversionRates: [:]
        )
        XCTAssertNil(unpricedOnly.costSummary.pricedTotal)
        XCTAssertEqual(LocalUsageActivity.summaryCostText(unpricedOnly.costSummary), "缺价")

        let mixed = LocalUsageActivity.build(
            enabledSources: [.claude],
            claude: ClaudeUsageResult(
                days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
                recentEvents: [
                    item("paid-model", input: 1_000_000),
                    item("private-model", input: 1_000_000),
                ]),
            range: .day, todayKey: todayKey, estimator: estimator, conversionRates: [:]
        )
        XCTAssertEqual(LocalUsageActivity.summaryCostText(mixed.costSummary), "至少 $1.00")
    }

    func testCSVExportLeavesUnpricedAndMissingProviderBlankAndNeutralizesFormulas() throws {
        let now = try fixedNow
        let estimator = APICostEstimator(snapshots: [
            .init(model: "free-model", aliases: [], effectiveFrom: "2026-01-01",
                  currency: "USD",
                  perMillion: .init(newInput: 0, cachedInput: 0, cacheCreation: 0, output: 0, reasoningOutput: nil)),
        ])
        let openCode = OpenCodeUsageResult(
            days: [], models: [], todayHours: [],
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .opencode, granularity: .request,
                      timestamp: now, usageDate: todayKey,
                      model: "=SUM(A1:A2)", upstreamProvider: "openai",
                      tally: .init(input: 100, output: 50), nativeEstimatedCostUSD: nil),
            ])
        )
        let claude = ClaudeUsageResult(
            days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
            recentEvents: LocalUsageActivity.bounded([
                .init(id: "", source: .claude, granularity: .request,
                      timestamp: now.addingTimeInterval(-60), usageDate: todayKey,
                      model: "free-model", upstreamProvider: nil,
                      tally: .init(input: 200), nativeEstimatedCostUSD: nil),
            ])
        )
        let snapshot = LocalUsageActivity.build(
            enabledSources: [.claude, .opencode, .copilot],
            claude: claude, openCode: openCode,
            range: .day, todayKey: todayKey, estimator: estimator, conversionRates: [:]
        )
        let csv = LocalUsageActivity.makeCSV(
            snapshot: snapshot, rangeTitle: "今日", todayKey: todayKey,
            timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 0)),
            estimator: estimator, conversionRates: [:]
        )
        let rows = csv.split(separator: "\n").map {
            $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        }

        XCTAssertEqual(rows[0].first, "时间")
        XCTAssertEqual(rows[0].last, "API等价参考(USD)")
        // 首行 OpenCode 缺价模型：公式被中和、供应商为 openai、金额留空（绝非 0.00）
        XCTAssertEqual(rows[1][1], "OpenCode")
        XCTAssertEqual(rows[1][3], "openai")
        XCTAssertEqual(rows[1][4], "'=SUM(A1:A2)")
        XCTAssertEqual(rows[1].last, "")
        // 第二行 Claude 已知零价模型：供应商留空、金额为 0.000000
        XCTAssertEqual(rows[2][1], "Claude")
        XCTAssertEqual(rows[2][3], "")
        XCTAssertEqual(rows[2].last, "0.000000")
        XCTAssertTrue(csv.contains("本地会话日志统计，非平台账单或代理请求日志"))
        XCTAssertTrue(csv.contains("无逐请求明细来源（仅提供汇总）：GitHub Copilot"))
    }

    func testCollectorsPopulateRecentEventsFromSyntheticLocalFixtures() throws {
        let now = try fixedNow
        let calendar = try utcCalendar

        // 1. Claude Code
        let claudeRoot = try makeTempDir("claude")
        defer { try? FileManager.default.removeItem(at: claudeRoot) }
        let claudeFile = claudeRoot.appendingPathComponent("session.jsonl")
        let claudeLine = #"{"type":"assistant","timestamp":"2026-10-03T10:15:00.000Z","requestId":"req-1","sessionId":"s1","cwd":"/tmp/synthetic-proj","message":{"id":"msg-1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_creation_input_tokens":20,"cache_read_input_tokens":300,"output_tokens":50}}}"#
        try Data((claudeLine + "\n").utf8).write(to: claudeFile)
        let claudeResult = ClaudeUsage.load(projectsDirectory: claudeRoot, now: now)
        XCTAssertEqual(claudeResult.recentEvents.count, 1)
        XCTAssertEqual(claudeResult.recentEvents[0].granularity, .request)
        XCTAssertEqual(claudeResult.recentEvents[0].model, "opus-5-5")
        XCTAssertNil(claudeResult.recentEvents[0].upstreamProvider)
        XCTAssertEqual(claudeResult.recentEvents[0].totalTokens, 470)

        // 2. Codex (eventDelta, 0-delta skipped)
        let codexRoot = try makeTempDir("codex")
        defer { try? FileManager.default.removeItem(at: codexRoot) }
        let codexFile = codexRoot.appendingPathComponent("rollout-1.jsonl")
        let codexLines = [
            #"{"type":"session_meta","timestamp":"2026-10-03T10:00:00.000Z","payload":{"id":"codex-s1","cwd":"/tmp/proj"}}"#,
            #"{"type":"turn_context","timestamp":"2026-10-03T10:00:01.000Z","payload":{"model":"gpt-5.4","effort":"high"}}"#,
            #"{"type":"event_msg","timestamp":"2026-10-03T10:05:00.000Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":100,"reasoning_output_tokens":30,"total_tokens":600}}}}"#,
            // 相同累计值（零增量）不应生成空事件
            #"{"type":"event_msg","timestamp":"2026-10-03T10:06:00.000Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":100,"reasoning_output_tokens":30,"total_tokens":600}}}}"#,
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: codexFile)
        let codexResult = CodexUsage.load(sessionsDirectory: codexRoot, now: now)
        XCTAssertEqual(codexResult.recentEvents.count, 1)
        XCTAssertEqual(codexResult.recentEvents[0].granularity, .eventDelta)
        XCTAssertEqual(codexResult.recentEvents[0].model, "gpt-5.4 (high)")
        XCTAssertNil(codexResult.recentEvents[0].upstreamProvider)
        XCTAssertEqual(codexResult.recentEvents[0].tally, .init(input: 300, cached: 200, output: 70, reasoning: 30))

        // 3. Kimi Code
        let kimiHome = try makeTempDir("kimi")
        defer { try? FileManager.default.removeItem(at: kimiHome) }
        let kimiWireDir = kimiHome
            .appendingPathComponent("sessions/ws1/sess1/agents/main", isDirectory: true)
        try FileManager.default.createDirectory(at: kimiWireDir, withIntermediateDirectories: true)
        let kimiLine = #"{"type":"usage.record","time":"2026-10-03T11:00:00.000Z","model":"k3-agent","usage":{"inputOther":40,"inputCacheRead":60,"inputCacheCreation":10,"output":25}}"#
        try Data((kimiLine + "\n").utf8).write(to: kimiWireDir.appendingPathComponent("wire.jsonl"))
        let kimiResult = try KimiUsage.load(homeDirectories: [kimiHome], now: now, calendar: calendar)
        XCTAssertEqual(kimiResult.recentEvents.count, 1)
        XCTAssertEqual(kimiResult.recentEvents[0].model, "k3-agent")
        XCTAssertEqual(kimiResult.recentEvents[0].totalTokens, 135)
        XCTAssertNil(kimiResult.recentEvents[0].upstreamProvider)

        // 4. Gemini CLI
        let geminiRoot = try makeTempDir("gemini")
        defer { try? FileManager.default.removeItem(at: geminiRoot) }
        let geminiChats = geminiRoot.appendingPathComponent("proj/chats", isDirectory: true)
        try FileManager.default.createDirectory(at: geminiChats, withIntermediateDirectories: true)
        let geminiLines = [
            #"{"sessionId":"g1"}"#,
            #"{"id":"m1","timestamp":"2026-10-03T11:30:00.000Z","type":"gemini","model":"gemini-3.8-flash","tokens":{"input":100,"cached":40,"output":20,"thoughts":10}}"#,
        ].joined(separator: "\n") + "\n"
        try Data(geminiLines.utf8).write(to: geminiChats.appendingPathComponent("s.jsonl"))
        let geminiResult = try GeminiUsage.load(sessionsRoot: geminiRoot, now: now, calendar: calendar)
        XCTAssertEqual(geminiResult.recentEvents.count, 1)
        XCTAssertEqual(geminiResult.recentEvents[0].model, "gemini-3.8-flash")
        XCTAssertEqual(geminiResult.recentEvents[0].tally, .init(input: 60, cached: 40, output: 20, reasoning: 10))
        XCTAssertNil(geminiResult.recentEvents[0].upstreamProvider)
    }

    func testCollectorExceedingPerSourceLimitKeepsFullHourlyAndDailyTotalsAndFlagsTruncation() throws {
        let now = try fixedNow
        let claudeRoot = try makeTempDir("claude-over-limit")
        defer { try? FileManager.default.removeItem(at: claudeRoot) }

        // 构造 230 条当日请求（超过 200 条明细上限）：
        // 前 30 条在 09:00（每条 100 input），后 200 条在 10:00（每条 100 input）。
        var lines: [String] = []
        for idx in 0..<230 {
            let hour = idx < 30 ? 9 : 10
            let minute = (idx % 60)
            let second = (idx / 60)
            let ts = String(format: "2026-10-03T%02d:%02d:%02d.000Z", hour, minute, second)
            let model = idx < 30 ? "claude-haiku-4-5" : "claude-opus-5-5"
            lines.append(#"{"type":"assistant","timestamp":"\#(ts)","requestId":"req-\#(idx)","sessionId":"s1","cwd":"/tmp/p","message":{"id":"msg-\#(idx)","model":"\#(model)","usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#)
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: claudeRoot.appendingPathComponent("session.jsonl"))

        let result = ClaudeUsage.load(projectsDirectory: claudeRoot, now: now)
        let today = try XCTUnwrap(result.today)
        // 1. 完整聚合与小时图绝不受 200 条明细上限影响
        XCTAssertEqual(today.messageCount, 230)
        XCTAssertEqual(today.totalTokens, 23_000)
        XCTAssertEqual(result.todayHours.reduce(0) { $0 + $1.totalTokens }, 23_000)
        XCTAssertEqual(result.dayModels[todayKey]?["haiku-4-5"]?.total, 3_000)
        XCTAssertEqual(result.dayModels[todayKey]?["opus-5-5"]?.total, 20_000)

        // 2. 明细列表有界截断到 200，同时记录真实总数 230
        XCTAssertEqual(result.recentEvents.count, LocalUsageActivity.perSourceLimit)
        XCTAssertEqual(result.recentEventsTotalCount, 230)

        // 3. Snapshot 显式暴露截断状态，不把截断样本小计伪装成完整期间总量
        let snapshot = LocalUsageActivity.build(
            enabledSources: [.claude],
            claude: result,
            range: .day,
            todayKey: todayKey
        )
        XCTAssertTrue(snapshot.isTruncatedInCurrentScope)
        XCTAssertTrue(snapshot.isPartialSample)
        XCTAssertEqual(snapshot.totalTokens, 20_000)
        XCTAssertLessThan(snapshot.totalTokens, today.totalTokens)
        XCTAssertEqual(snapshot.activeTruncatedSources, [
            .init(source: .claude, retainedCount: 200, totalCount: 230, oldestRetainedDate: todayKey),
        ])
        let note = try XCTUnwrap(snapshot.sampleScopeNote(rangeTitle: "今日"))
        XCTAssertTrue(note.contains("200/230"), note)
        XCTAssertTrue(note.contains("非今日完整总量"), note)

        // 4. CSV 导出必须带出截断覆盖说明
        let csv = LocalUsageActivity.makeCSV(snapshot: snapshot, rangeTitle: "今日", todayKey: todayKey)
        XCTAssertTrue(csv.contains("覆盖说明"), csv)
        XCTAssertTrue(csv.contains("200/230"), csv)
    }

    func testTruncationOnlyFlagsDayScopeWhenOldestRetainedLandsOnTodayAndFlagsMonthWindow() throws {
        let now = try fixedNow
        let yesterday = "2026-10-02"
        // 昨日 180 条 + 今日 20 条保留在 200 条内，另有 50 条更早记录在昨日之前被截断（总 250 条）
        var retained: [LocalUsageActivityItem] = []
        for idx in 0..<20 {
            retained.append(.init(
                id: "", source: .claude, granularity: .request,
                timestamp: now.addingTimeInterval(Double(-idx * 60)), usageDate: todayKey,
                model: "opus-5-5", upstreamProvider: nil,
                tally: .init(input: 100), nativeEstimatedCostUSD: nil))
        }
        let yesterdayNoon = now.addingTimeInterval(-86_400)
        for idx in 0..<180 {
            retained.append(.init(
                id: "", source: .claude, granularity: .request,
                timestamp: yesterdayNoon.addingTimeInterval(Double(-idx * 60)), usageDate: yesterday,
                model: "opus-5-5", upstreamProvider: nil,
                tally: .init(input: 100), nativeEstimatedCostUSD: nil))
        }
        let claude = ClaudeUsageResult(
            days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
            recentEvents: LocalUsageActivity.bounded(retained),
            recentEventsTotalCount: 250
        )

        // 1D：最老保留记录已在昨日（< 今日），因此今日 20 条完整，不误报 1D 截断
        let daySnapshot = LocalUsageActivity.build(
            enabledSources: [.claude], claude: claude, range: .day, todayKey: todayKey)
        XCTAssertEqual(daySnapshot.items.count, 20)
        XCTAssertFalse(daySnapshot.isTruncatedInCurrentScope)
        XCTAssertFalse(daySnapshot.isPartialSample)
        XCTAssertNil(daySnapshot.sampleScopeNote(rangeTitle: "今日"))

        // 7D：最老保留记录在昨日（>= 7D 起点），因此 7D 被截断
        let weekSnapshot = LocalUsageActivity.build(
            enabledSources: [.claude], claude: claude, range: .week, todayKey: todayKey)
        XCTAssertTrue(weekSnapshot.isTruncatedInCurrentScope)
        XCTAssertTrue(weekSnapshot.isPartialSample)

        // 30D 未达 200 条上限时也必须标注仅覆盖近 7 天实时扫描窗
        let smallClaude = ClaudeUsageResult(
            days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
            recentEvents: LocalUsageActivity.bounded(Array(retained.prefix(5))),
            recentEventsTotalCount: 5
        )
        let monthSnapshot = LocalUsageActivity.build(
            enabledSources: [.claude], claude: smallClaude, range: .month, todayKey: todayKey)
        XCTAssertFalse(monthSnapshot.isTruncatedInCurrentScope)
        XCTAssertTrue(monthSnapshot.exceedsLiveScanWindow)
        XCTAssertTrue(monthSnapshot.isPartialSample)
        XCTAssertTrue(try XCTUnwrap(monthSnapshot.sampleScopeNote(rangeTitle: "近 30 天")).contains("近 7 天"))
    }

    func testTruncationBannerKeepsSourceRetainedCountBeforeAndAfterFiltering() throws {
        let now = try fixedNow
        let longModel = "custom-relay/experimental-super-long-model-name-2026-10-03-preview-build-99"
        let longProvider = "very-long-upstream-provider-name"
        var rawOpenCode: [LocalUsageActivityItem] = [
            .init(id: "", source: .opencode, granularity: .request,
                  timestamp: now.addingTimeInterval(-60), usageDate: todayKey,
                  model: longModel, upstreamProvider: longProvider,
                  tally: .init(input: 50_000, cached: 100_000, output: 5_000),
                  nativeEstimatedCostUSD: nil),
        ]
        for idx in 1..<245 {
            rawOpenCode.append(.init(
                id: "", source: .opencode, granularity: .request,
                timestamp: now.addingTimeInterval(Double(-60 - idx * 30)), usageDate: todayKey,
                model: "openai/gpt-5", upstreamProvider: "openai",
                tally: .init(input: 1_000, output: 200),
                nativeEstimatedCostUSD: nil))
        }
        let openCodeBatch = LocalUsageActivity.boundedBatch(rawOpenCode)
        let openCode = OpenCodeUsageResult(
            days: [], models: [], todayHours: [],
            recentEvents: openCodeBatch.items,
            recentEventsTotalCount: openCodeBatch.totalCount
        )
        let claudeBatch = LocalUsageActivity.boundedBatch([
            .init(id: "", source: .claude, granularity: .request,
                  timestamp: now.addingTimeInterval(-120), usageDate: todayKey,
                  model: "opus-5-5", upstreamProvider: nil,
                  tally: .init(input: 1_000, output: 500), nativeEstimatedCostUSD: nil),
            .init(id: "", source: .claude, granularity: .request,
                  timestamp: now.addingTimeInterval(-180), usageDate: todayKey,
                  model: "opus-5-5", upstreamProvider: nil,
                  tally: .init(input: 1_000, output: 500), nativeEstimatedCostUSD: nil),
        ])
        let claude = ClaudeUsageResult(
            days: [], models: [], projects: [], todayHours: [], weekCompare: .empty, skills: [],
            recentEvents: claudeBatch.items,
            recentEventsTotalCount: claudeBatch.totalCount
        )

        // 1. 筛选前：OpenCode 截断 200/245，Claude 完整 2/2；总样本 202 条
        let unfiltered = LocalUsageActivity.build(
            enabledSources: [.claude, .opencode],
            claude: claude, openCode: openCode,
            range: .day, todayKey: todayKey
        )
        XCTAssertEqual(unfiltered.items.count, 202)
        XCTAssertEqual(unfiltered.activeTruncatedSources.map(\.source), [.opencode])
        XCTAssertEqual(unfiltered.activeTruncatedSources.first?.retainedCount, 200)
        XCTAssertEqual(unfiltered.activeTruncatedSources.first?.totalCount, 245)
        let unfilteredNote = try XCTUnwrap(unfiltered.sampleScopeNote(rangeTitle: "今日"))
        XCTAssertTrue(unfilteredNote.contains("OpenCode 仅保留最近 200/245 条"), unfilteredNote)

        // 2. 按供应商 + 模型筛到仅剩 1 条匹配时：截断提示仍报告源实际保留数 200/245，绝不误报 1/245
        let filteredOne = LocalUsageActivity.build(
            enabledSources: [.claude, .opencode],
            claude: claude, openCode: openCode,
            filter: .init(source: .opencode, upstreamProvider: longProvider, model: longModel),
            range: .day, todayKey: todayKey
        )
        XCTAssertEqual(filteredOne.items.count, 1)
        XCTAssertEqual(filteredOne.activeTruncatedSources.first?.retainedCount, 200)
        XCTAssertEqual(filteredOne.activeTruncatedSources.first?.totalCount, 245)
        let filteredNote = try XCTUnwrap(filteredOne.sampleScopeNote(rangeTitle: "今日"))
        XCTAssertTrue(filteredNote.contains("OpenCode 仅保留最近 200/245 条"), filteredNote)
        XCTAssertFalse(filteredNote.contains("1/245"), filteredNote)

        // 3. 切到未截断来源（Claude）时：不再误报截断
        let filteredUntruncated = LocalUsageActivity.build(
            enabledSources: [.claude, .opencode],
            claude: claude, openCode: openCode,
            filter: .init(source: .claude),
            range: .day, todayKey: todayKey
        )
        XCTAssertEqual(filteredUntruncated.items.count, 2)
        XCTAssertFalse(filteredUntruncated.isTruncatedInCurrentScope)
        XCTAssertFalse(filteredUntruncated.isPartialSample)
        XCTAssertNil(filteredUntruncated.sampleScopeNote(rangeTitle: "今日"))
    }

    @MainActor
    func testOverviewActivityCardControlsStayInside420ptPanelWithLongNames() async throws {
        let now = try fixedNow
        let longModel = "custom-relay/experimental-super-long-model-name-2026-10-03-preview-build-99"
        let longProvider = "very-long-upstream-provider-name-relay-gateway-production-cluster"
        var rawEvents: [LocalUsageActivityItem] = [
            .init(id: "", source: .opencode, granularity: .request,
                  timestamp: now, usageDate: todayKey,
                  model: longModel, upstreamProvider: longProvider,
                  tally: .init(input: 50_000, cached: 100_000, output: 5_000),
                  nativeEstimatedCostUSD: nil),
        ]
        for idx in 1..<245 {
            rawEvents.append(.init(
                id: "", source: .opencode, granularity: .request,
                timestamp: now.addingTimeInterval(Double(-idx * 30)), usageDate: todayKey,
                model: "openai/gpt-5", upstreamProvider: "openai",
                tally: .init(input: 1_000, output: 200),
                nativeEstimatedCostUSD: nil))
        }
        let batch = LocalUsageActivity.boundedBatch(rawEvents)
        let openCode = OpenCodeUsageResult(
            days: [], models: [], todayHours: [],
            recentEvents: batch.items,
            recentEventsTotalCount: batch.totalCount
        )
        let card = ScrollView {
            OverviewActivityCard(
                enabledSources: [.opencode, .copilot],
                openCode: openCode,
                range: .day,
                initialFilter: .init(source: .opencode, upstreamProvider: longProvider, model: longModel),
                onOpenModel: { _, _ in }
            )
            .padding(14)
        }
        .frame(width: Theme.panelWidth, height: Theme.panelHeight, alignment: .top)
        .environment(\.usageNow, now)

        let host = NSHostingController(rootView: card)
        let panel = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: Theme.panelHeight)
        let window = NSWindow(contentRect: panel, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = host
        window.setFrame(panel, display: true)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func find(_ name: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == name || node.accessibilityLabel?() == name { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(name, in: child as AnyObject) { return match }
            }
            return nil
        }

        func collectLeafAXNodes(in node: AnyObject) -> [AnyObject] {
            let children = node.accessibilityChildren?() ?? []
            if children.isEmpty { return [node] }
            return children.flatMap { collectLeafAXNodes(in: $0 as AnyObject) }
        }

        func collectAllViews(in view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(collectAllViews)
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while (host.view.bounds.width < Theme.panelWidth - 1
               || find("TokenMeter.Activity.SourceFilter", in: host.view) == nil)
              && ContinuousClock.now < deadline {
            if window.frame.size != panel.size {
                window.setFrame(panel, display: true)
            }
            host.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }

        // 1. 宿主窗口与 ScrollView 文档宽度必须稳定在 420×600，既不塌陷为 0 也不被超长名称撑宽
        XCTAssertEqual(host.view.bounds.width, Theme.panelWidth, accuracy: 1,
                       "宿主宽度异常: \(host.view.bounds)")
        XCTAssertEqual(host.view.bounds.height, Theme.panelHeight, accuracy: 1,
                       "宿主高度异常: \(host.view.bounds)")
        for view in collectAllViews(in: host.view) {
            XCTAssertLessThanOrEqual(
                view.frame.width, Theme.panelWidth + 1,
                "子视图 \(type(of: view)) 被撑宽超过 420pt: \(view.frame)"
            )
        }

        // 2. 验证来源/供应商/模型三个菜单控件及重置、导出按钮全部留在 420pt 的 14pt 页边距内（1pt 取整余量）
        let contentBounds = panel.insetBy(dx: 14 - 1, dy: 0)
        let expectedControls: [(id: String, role: NSAccessibility.Role, maxWidth: CGFloat?)] = [
            ("TokenMeter.Activity.SourceFilter", .popUpButton, 122),
            ("TokenMeter.Activity.ProviderFilter", .popUpButton, 132),
            ("TokenMeter.Activity.ModelFilter", .popUpButton, 162),
            ("TokenMeter.Activity.ResetFilter", .button, nil),
            ("导出近期明细 CSV", .button, nil),
        ]
        for expected in expectedControls {
            let node = try XCTUnwrap(find(expected.id, in: host.view), expected.id)
            XCTAssertEqual(node.accessibilityRole?(), expected.role, expected.id)
            let screenFrame = try XCTUnwrap(node.accessibilityFrame?(), expected.id)
            let local = host.view.convert(window.convertFromScreen(screenFrame), from: nil)
            XCTAssertFalse(local.isEmpty, "控件尺寸为空: \(expected.id)")
            XCTAssertTrue(
                local.minX >= contentBounds.minX && local.maxX <= contentBounds.maxX,
                "控件越出 420pt 边距(\(contentBounds)): \(expected.id) frame=\(local)"
            )
            if let maxWidth = expected.maxWidth {
                XCTAssertLessThanOrEqual(
                    local.width, maxWidth,
                    "菜单控件超出最大宽度 \(maxWidth): \(expected.id) frame=\(local)"
                )
            }
        }

        // 3. 验证卡片内所有可见叶子元素（含超长供应商徽标、模型名、截断横幅、脚注）均未横向越界
        let leaves = collectLeafAXNodes(in: host.view)
        XCTAssertGreaterThan(leaves.count, 10)
        for leaf in leaves {
            guard let screenFrame = leaf.accessibilityFrame?(), !screenFrame.isEmpty else { continue }
            let local = host.view.convert(window.convertFromScreen(screenFrame), from: nil)
            XCTAssertTrue(
                local.minX >= contentBounds.minX && local.maxX <= contentBounds.maxX,
                "叶子元素越出 420pt 边距(\(contentBounds)): role=\(leaf.accessibilityRole?()?.rawValue ?? "nil") label=\(leaf.accessibilityLabel?() ?? "nil") frame=\(local)"
            )
        }
    }

    @MainActor
    func testSingleSourceLockedActivityHidesSourcePickerAndStaysInside420pt() async throws {
        let now = try fixedNow
        let longModel = "custom-relay/experimental-super-long-model-name-2026-10-03-preview-build-99"
        let longProvider = "very-long-upstream-provider-name-relay-gateway-production-cluster"
        let batch = LocalUsageActivity.boundedBatch([
            .init(id: "", source: .opencode, granularity: .request,
                  timestamp: now, usageDate: todayKey,
                  model: longModel, upstreamProvider: longProvider,
                  tally: .init(input: 50_000, cached: 100_000, output: 5_000),
                  nativeEstimatedCostUSD: nil),
        ])
        let openCode = OpenCodeUsageResult(
            days: [], models: [], todayHours: [],
            recentEvents: batch.items,
            recentEventsTotalCount: batch.totalCount
        )
        // 未额外筛选供应商/模型时：锁定来源模式不显示「来源」下拉，也不误显「重置」按钮
        let card = ScrollView {
            OverviewActivityCard(
                enabledSources: [.opencode],
                openCode: openCode,
                range: .day,
                lockedSource: .opencode,
                embeddedInCard: true
            )
            .padding(14)
        }
        .frame(width: Theme.panelWidth, height: Theme.panelHeight, alignment: .top)
        .environment(\.usageNow, now)

        let host = NSHostingController(rootView: card)
        let panel = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: Theme.panelHeight)
        let window = NSWindow(contentRect: panel, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = host
        window.setFrame(panel, display: true)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func find(_ name: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == name || node.accessibilityLabel?() == name { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(name, in: child as AnyObject) { return match }
            }
            return nil
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while (host.view.bounds.width < Theme.panelWidth - 1
               || find("TokenMeter.Activity.ProviderFilter", in: host.view) == nil)
              && ContinuousClock.now < deadline {
            if window.frame.size != panel.size { window.setFrame(panel, display: true) }
            host.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(host.view.bounds.width, Theme.panelWidth, accuracy: 1)
        XCTAssertNil(find("TokenMeter.Activity.SourceFilter", in: host.view), "单来源锁定模式不应渲染多余的来源筛选器")
        XCTAssertNil(find("TokenMeter.Activity.ResetFilter", in: host.view), "单来源未额外筛选时不应误显重置按钮")

        let contentBounds = panel.insetBy(dx: 14 - 1, dy: 0)
        for (id, maxWidth) in [("TokenMeter.Activity.ProviderFilter", CGFloat(132)),
                               ("TokenMeter.Activity.ModelFilter", CGFloat(162))] {
            let node = try XCTUnwrap(find(id, in: host.view), id)
            let screenFrame = try XCTUnwrap(node.accessibilityFrame?(), id)
            let local = host.view.convert(window.convertFromScreen(screenFrame), from: nil)
            XCTAssertFalse(local.isEmpty, id)
            XCTAssertTrue(local.minX >= contentBounds.minX && local.maxX <= contentBounds.maxX, "\(id) \(local)")
            XCTAssertLessThanOrEqual(local.width, maxWidth, "\(id) \(local)")
        }
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenMeter-Activity-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
