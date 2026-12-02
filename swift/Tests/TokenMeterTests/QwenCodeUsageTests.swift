import Foundation
import XCTest
@testable import TokenMeter

final class QwenCodeUsageTests: XCTestCase {
    func testCollectorRegistryIncludesQwenAsProductSource() throws {
        let collector = try XCTUnwrap(LocalUsageCollectorRegistry.collector(for: .qwen))
        XCTAssertEqual(collector.displayName, "Qwen Code")
        XCTAssertEqual(collector.dataPath, QwenCodeUsage.usageRecordURL)
    }

    func testLoadsOfficialAggregateWithoutReadingConversationContent() throws {
        let fixture = try makeFixture(lines: [
            record(
                sessionID: "session-a",
                timestamp: milliseconds("2026-08-12T09:15:00Z"),
                models: [
                    "qwen3-coder": model(
                        requests: 3,
                        input: 1_000,
                        output: 200,
                        cached: 600,
                        thoughts: 50
                    ),
                ],
                extra: ["privateConversation": "must never leave the decoder"]
            ),
            record(
                sessionID: "session-b",
                timestamp: milliseconds("2026-08-12T10:30:00Z"),
                models: [
                    "qwen3-coder": model(
                        requests: 1,
                        input: 40,
                        output: 10,
                        cached: 5,
                        thoughts: 2
                    ),
                    "qwen3-max": model(
                        requests: 2,
                        input: 20,
                        output: 8,
                        cached: 100, // 损坏值不允许把非缓存输入扣成负数
                        thoughts: 1
                    ),
                ]
            ),
        ], finalNewline: false)
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture,
            now: date("2026-08-12T12:00:00Z"),
            calendar: utcCalendar()
        )

        let today = try XCTUnwrap(result.today)
        XCTAssertEqual(today.inputTokens, 435)
        XCTAssertEqual(today.cachedInputTokens, 625)
        XCTAssertEqual(today.outputTokens, 218)
        XCTAssertEqual(today.reasoningTokens, 53)
        XCTAssertEqual(today.totalTokens, 1_331)
        XCTAssertEqual(today.messageCount, 6)
        XCTAssertEqual(today.sessionCount, 2)
        XCTAssertEqual(
            try XCTUnwrap(today.cacheHitRate),
            625.0 / 1_060.0 * 100,
            accuracy: 0.000_001
        )

        XCTAssertEqual(result.models.map(\.model), ["qwen3-coder", "qwen3-max"])
        XCTAssertEqual(result.models[0].totalTokens, 1_302)
        XCTAssertEqual(result.models[0].messageCount, 4)
        XCTAssertEqual(result.todayHours[9].totalTokens, 1_250)
        XCTAssertEqual(result.todayHours[10].totalTokens, 81)
        XCTAssertEqual(result.todayHours.reduce(0) { $0 + $1.totalTokens }, today.totalTokens)
    }

    func testDeduplicatesSessionByKeepingLastCompleteRecord() throws {
        let fixture = try makeFixture(lines: [
            record(
                sessionID: "same-session",
                timestamp: milliseconds("2026-08-12T08:00:00Z"),
                models: ["qwen3": model(requests: 1, input: 10, output: 2)]
            ),
            record(
                sessionID: "same-session",
                timestamp: milliseconds("2026-08-12T11:00:00Z"),
                models: ["qwen3": model(requests: 2, input: 30, output: 4)]
            ),
            "{not valid json",
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture,
            now: date("2026-08-12T12:00:00Z"),
            calendar: utcCalendar()
        )

        XCTAssertEqual(result.weekTotal, 34)
        XCTAssertEqual(result.weekMessages, 2)
        XCTAssertEqual(result.weekSessions, 1)
        XCTAssertEqual(result.todayHours[8].totalTokens, 0)
        XCTAssertEqual(result.todayHours[11].totalTokens, 34)
    }

    func testInvalidDuplicateCannotEraseLastValidSessionRecord() throws {
        let valid = record(
            sessionID: "same-session",
            timestamp: milliseconds("2026-08-12T09:00:00Z"),
            models: ["qwen3": model(requests: 2, input: 30, output: 4)]
        )
        let invalidFields: [[String: Any]] = [
            ["version": 2],
            ["version": NSNull()],
            ["timestamp": NSNull()],
            ["timestamp": 0],
            ["timestamp": -1],
        ]
        for fields in invalidFields {
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(valid.utf8)) as? [String: Any])
            for (key, value) in fields { object[key] = value }
            let invalid = try XCTUnwrap(String(
                data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
            let fixture = try makeFixture(lines: [valid, invalid], finalNewline: false)
            defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

            let result = try QwenCodeUsage.load(
                usageRecordURL: fixture, now: date("2026-08-12T12:00:00Z"),
                calendar: utcCalendar())

            XCTAssertEqual(result.weekTotal, 34, "Invalid duplicate: \(fields)")
            XCTAssertEqual(result.weekMessages, 2)
            XCTAssertEqual(result.weekSessions, 1)
            XCTAssertEqual(result.models.first?.totalTokens, 34)
            XCTAssertEqual(result.todayHours[9].totalTokens, 34)
            XCTAssertEqual(result.dayModels["2026-08-12"]?["qwen3"]?.total, 34)
        }
    }

    func testMissingOrNullModelsCannotEraseValidUsage() throws {
        let valid = record(
            sessionID: "same-session",
            timestamp: milliseconds("2026-08-12T09:00:00Z"),
            models: ["qwen3": model(requests: 2, input: 30, output: 4)]
        )
        for nullModels in [false, true] {
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(valid.utf8)) as? [String: Any])
            if nullModels {
                object["models"] = NSNull()
            } else {
                object.removeValue(forKey: "models")
            }
            object["timestamp"] = milliseconds("2026-08-12T10:00:00Z")
            let invalid = try XCTUnwrap(String(
                data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
            for finalNewline in [false, true] {
                let fixture = try makeFixture(lines: [valid, invalid], finalNewline: finalNewline)
                defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
                let result = try QwenCodeUsage.load(
                    usageRecordURL: fixture, now: date("2026-08-12T12:00:00Z"),
                    calendar: utcCalendar())

                XCTAssertEqual(result.weekTotal, 34)
                XCTAssertEqual(result.weekMessages, 2)
                XCTAssertEqual(result.weekSessions, 1)
                XCTAssertEqual(result.models.first?.totalTokens, 34)
                XCTAssertEqual(result.todayHours[9].totalTokens, 34)
                XCTAssertEqual(result.todayHours[10].totalTokens, 0)
                XCTAssertEqual(result.dayModels["2026-08-12"]?["qwen3"]?.total, 34)
                XCTAssertEqual(result.daySessions, ["2026-08-12": 1])
            }
        }
    }

    func testMissingOrNullModelsAloneDoesNotConfirmEmptyUsage() throws {
        for modelsField in ["", #","models":null"#] {
            let line = #"{"version":1,"sessionId":"incomplete","timestamp":1786525200000"# +
                modelsField + "}"
            let fixture = try makeFixture(lines: [line])
            defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
            XCTAssertThrowsError(try QwenCodeUsage.load(usageRecordURL: fixture)) { error in
                XCTAssertEqual(error as? QwenCodeUsageError, .invalidSummary)
            }
        }
    }

    func testBlankSummaryConfirmsNoUsage() throws {
        let fixture = try makeFixture(lines: ["", " \t\r", ""], finalNewline: false)
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(usageRecordURL: fixture)
        XCTAssertEqual(result.weekTotal, 0)
        XCTAssertEqual(result.weekSessions, 0)
        XCTAssertTrue(result.daySessions.isEmpty)
        XCTAssertTrue(result.dayModels.isEmpty)
    }

    func testUnreadableSummaryIsNotAConfirmedEmptyFile() throws {
        let fixture = try makeFixture(lines: [])
        let directory = fixture.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertThrowsError(try QwenCodeUsage.load(usageRecordURL: directory)) { error in
            XCTAssertEqual(error as? QwenCodeUsageError, .scanFailed)
        }
    }

    func testOversizedIncompleteSummaryDoesNotConfirmEmptyUsage() throws {
        let fixture = try makeFixture(lines: [String(repeating: "{", count: 4 * 1024 * 1024 + 1)],
                                      finalNewline: false)
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        XCTAssertThrowsError(try QwenCodeUsage.load(usageRecordURL: fixture)) { error in
            XCTAssertEqual(error as? QwenCodeUsageError, .invalidSummary)
        }
    }

    @MainActor
    func testMalformedRefreshKeepsLastGoodThenValidEmptyClearsFailure() async throws {
        guard RuntimeEnvironment.isIsolated else { throw XCTSkip("Requires isolated test host") }
        let now = Date()
        let calendar = Calendar.current
        let timestamp = Int64(calendar.startOfDay(for: now).timeIntervalSince1970 * 1_000)
        let fixture = try makeFixture(lines: [
            record(sessionID: "session", timestamp: timestamp,
                   models: ["qwen": model(requests: 1, input: 30, output: 4)]),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        let state = AppState()
        state.setQwenEnabled(true)
        let load: @Sendable () throws -> QwenCodeUsageResult = {
            try QwenCodeUsage.load(usageRecordURL: fixture, now: now, windowDays: 1, calendar: calendar)
        }
        await state.refreshQwen(force: true, load: load)
        XCTAssertEqual(state.qwen.result?.weekTotal, 34)
        XCTAssertNil(state.qwen.error)
        let lastGood = try XCTUnwrap(state.qwen.result)
        let history = HistoryStore.all()
        let modelHistory = ModelUsageHistoryStore.shared.all()
        let day = try XCTUnwrap(lastGood.today?.date)
        XCTAssertEqual(history.first { $0.date == day }?.bySource[.qwen], 34)
        XCTAssertEqual(modelHistory.first { $0.date == day }?.bySource[.qwen]?.models["qwen"]?.total, 34)
        let revision = state.historyRevision

        try Data("{malformed".utf8).write(to: fixture)
        await state.refreshQwen(force: true, load: load)
        XCTAssertEqual(state.qwen.result, lastGood)
        XCTAssertEqual(state.qwen.error, QwenCodeUsageError.invalidSummary.errorDescription)
        XCTAssertEqual(HistoryStore.all(), history)
        XCTAssertEqual(ModelUsageHistoryStore.shared.all(), modelHistory)
        XCTAssertEqual(state.historyRevision, revision)
        XCTAssertTrue(SourceCollectionPresentation(hasResult: state.qwen.result != nil,
            loading: state.qwen.loading, error: state.qwen.error).showingLastGood)

        try FileManager.default.removeItem(at: fixture)
        await state.refreshQwen(force: true, load: load)
        XCTAssertEqual(state.qwen.result, lastGood)
        XCTAssertEqual(state.qwen.error, QwenCodeUsageError.dataUnavailable.errorDescription)
        XCTAssertEqual(state.historyRevision, revision)

        try Data().write(to: fixture)
        await state.refreshQwen(force: true, load: load)
        XCTAssertEqual(state.qwen.result?.weekTotal, 0)
        XCTAssertNil(state.qwen.error)
    }

    @MainActor
    func testCappedSummaryKeepsConfirmedDailyAndModelHistory() async throws {
        guard RuntimeEnvironment.isIsolated else { throw XCTSkip("Requires isolated test host") }
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let yesterdayRecord = record(sessionID: "before-cap-yesterday",
                                     timestamp: Int64(yesterday.timeIntervalSince1970 * 1_000),
                                     models: ["qwen": model(requests: 1, input: 1_000, output: 0)])
        let todayTime = Int64(today.timeIntervalSince1970 * 1_000)
        let todayRecord = record(sessionID: "before-cap-today", timestamp: todayTime,
                                 models: ["qwen": model(requests: 1, input: 3_000, output: 0)])
        let fixture = try makeFixture(lines: [yesterdayRecord, todayRecord])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        let state = AppState()
        state.setQwenEnabled(true)
        let load: @Sendable () throws -> QwenCodeUsageResult = {
            try QwenCodeUsage.load(usageRecordURL: fixture, now: now, windowDays: 2, calendar: calendar)
        }
        await state.refreshQwen(force: true, load: load)
        let lastGood = try XCTUnwrap(state.qwen.result)
        XCTAssertEqual(lastGood.days.map(\.totalTokens), [1_000, 3_000])
        let history = HistoryStore.all()
        let modelHistory = ModelUsageHistoryStore.shared.all()
        for day in lastGood.days {
            XCTAssertEqual(history.first { $0.date == day.date }?.bySource[.qwen], day.totalTokens)
            XCTAssertEqual(modelHistory.first { $0.date == day.date }?.bySource[.qwen]?.models["qwen"]?.total,
                           day.totalTokens)
        }
        let revision = state.historyRevision

        let tail = record(sessionID: "after-cap-today", timestamp: todayTime,
                          models: ["qwen": model(requests: 1, input: 2_000, output: 0)])
        let handle = try FileHandle(forWritingTo: fixture)
        do {
            defer { try? handle.close() }
            try handle.seek(toOffset: 64 * 1_024 * 1_024 + 4_096)
            try handle.write(contentsOf: Data("\n\(tail)\n".utf8))
        }

        await state.refreshQwen(force: true, load: load)
        XCTAssertEqual(state.qwen.result, lastGood)
        XCTAssertEqual(state.qwen.error, QwenCodeUsageError.summaryTooLarge.errorDescription)
        XCTAssertEqual(HistoryStore.all(), history)
        XCTAssertEqual(ModelUsageHistoryStore.shared.all(), modelHistory)
        XCTAssertEqual(state.historyRevision, revision)
        XCTAssertThrowsError(try QwenCodeUsage.load(
            usageRecordURL: fixture, now: now, windowDays: 90, calendar: calendar)) { error in
            XCTAssertEqual(error as? QwenCodeUsageError, .summaryTooLarge)
        }
    }

    func testLastValidEmptyRecordStillReplacesEarlierUsage() throws {
        let fixture = try makeFixture(lines: [
            record(sessionID: "same-session", timestamp: milliseconds("2026-08-12T09:00:00Z"),
                   models: ["qwen3": model(requests: 2, input: 30, output: 4)]),
            record(sessionID: "same-session", timestamp: milliseconds("2026-08-12T10:00:00Z"),
                   models: [:]),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture, now: date("2026-08-12T12:00:00Z"), calendar: utcCalendar())

        XCTAssertEqual(result.weekTotal, 0)
        XCTAssertEqual(result.weekMessages, 0)
        XCTAssertEqual(result.weekSessions, 1)
        XCTAssertTrue(result.models.isEmpty)
        XCTAssertTrue(result.dayModels.isEmpty)
    }

    func testValidDuplicateOutsideWindowDoesNotResurrectEarlierUsage() throws {
        for timestamp in ["2026-08-01T09:00:00Z", "2026-08-13T09:00:00Z"] {
            let fixture = try makeFixture(lines: [
                record(sessionID: "same-session", timestamp: milliseconds("2026-08-12T09:00:00Z"),
                       models: ["qwen3": model(requests: 2, input: 30, output: 4)]),
                record(sessionID: "same-session", timestamp: milliseconds(timestamp),
                       models: ["qwen3": model(requests: 3, input: 40, output: 5)]),
            ])
            defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

            let result = try QwenCodeUsage.load(
                usageRecordURL: fixture, now: date("2026-08-12T12:00:00Z"), calendar: utcCalendar())

            XCTAssertEqual(result.weekTotal, 0)
            XCTAssertEqual(result.weekSessions, 0)
            XCTAssertTrue(result.dayModels.isEmpty)
        }
    }

    func testFiltersOtherVersionsAndDatesAndFillsEmptyDays() throws {
        let fixture = try makeFixture(lines: [
            record(
                version: 2,
                sessionID: "future-version",
                timestamp: milliseconds("2026-08-12T08:00:00Z"),
                models: ["qwen": model(requests: 1, input: 999, output: 1)]
            ),
            record(
                sessionID: "too-old",
                timestamp: milliseconds("2026-08-05T23:59:59Z"),
                models: ["qwen": model(requests: 1, input: 999, output: 1)]
            ),
            record(
                sessionID: "in-range",
                timestamp: milliseconds("2026-08-07T01:00:00Z"),
                models: ["qwen": model(requests: 1, input: 7, output: 3)]
            ),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture,
            now: date("2026-08-12T12:00:00Z"),
            calendar: utcCalendar()
        )

        XCTAssertEqual(result.days.count, 7)
        XCTAssertEqual(result.days.map(\.date), [
            "2026-08-06", "2026-08-07", "2026-08-08", "2026-08-09",
            "2026-08-10", "2026-08-11", "2026-08-12",
        ])
        XCTAssertEqual(result.weekTotal, 10)
        XCTAssertEqual(result.days[1].sessionCount, 1)
        XCTAssertEqual(result.days[2].totalTokens, 0)
    }

    func testMissingUsageRecordIsReported() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenMeter-QwenMissing-\(UUID().uuidString).jsonl")

        XCTAssertThrowsError(try QwenCodeUsage.load(usageRecordURL: missing)) { error in
            XCTAssertEqual(error as? QwenCodeUsageError, .dataUnavailable)
        }
    }

    func testWiderWindowBackfillsOlderDays() throws {
        let fixture = try makeFixture(lines: [
            record(
                sessionID: "old-session",
                timestamp: milliseconds("2026-08-08T09:00:00Z"),   // 默认 7 天窗之外
                models: ["qwen3-coder": model(requests: 1, input: 100, output: 20)]
            ),
            record(
                sessionID: "today-session",
                timestamp: milliseconds("2026-08-20T10:00:00Z"),
                models: ["qwen3-max": model(requests: 1, input: 30, output: 5)]
            ),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        // 默认窗口只有最近 7 天
        let live = try QwenCodeUsage.load(
            usageRecordURL: fixture,
            now: date("2026-08-20T12:00:00Z"),
            calendar: utcCalendar())
        XCTAssertEqual(live.daySessions, ["2026-08-20": 1])

        // 回填窗口把 8 天前的明细捡回来
        let backfill = try QwenCodeUsage.load(
            usageRecordURL: fixture,
            now: date("2026-08-20T12:00:00Z"),
            windowDays: 15,
            calendar: utcCalendar())
        XCTAssertEqual(backfill.daySessions.count, 2)
        XCTAssertEqual(backfill.daySessions["2026-08-08"], 1)
        XCTAssertEqual(backfill.dayModels["2026-08-08"]?["qwen3-coder"]?.input, 100)
        XCTAssertEqual(backfill.days.count, 15)
    }

    func testResumedRunsKeepUsageAcrossShanghaiMidnight() throws {
        let fixture = try makeFixture(lines: [
            run(from: "2026-11-30T15:55:00Z", to: "2026-11-30T15:59:00Z", tokens: 1_000),
            run(from: "2026-11-30T16:01:00Z", to: "2026-11-30T16:02:00Z", tokens: 2_000),
        ], finalNewline: false)
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        var calendar = utcCalendar()
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture, now: date("2026-11-30T17:00:00Z"),
            windowDays: 2, calendar: calendar)

        XCTAssertEqual(result.weekTotal, 3_000)
        XCTAssertEqual(result.days.map(\.totalTokens), [1_000, 2_000])
        XCTAssertEqual(result.daySessions, ["2026-11-30": 1, "2026-12-01": 1])
        XCTAssertEqual(result.dayModels["2026-11-30"]?["qwen-max"]?.total, 1_000)
        XCTAssertEqual(result.dayModels["2026-12-01"]?["qwen-max"]?.total, 2_000)
        XCTAssertEqual(result.todayHours[0].totalTokens, 2_000)
    }


    func testTouchingRunsAndDuplicatePersistCountOneSessionPerDay() throws {
        let fixture = try makeFixture(lines: [
            run(from: "2026-11-30T15:00:00Z", to: "2026-11-30T15:20:00Z", tokens: 1_000),
            run(from: "2026-11-30T15:20:00Z", to: "2026-11-30T15:30:00Z", tokens: 2_000),
            run(from: "2026-11-30T15:20:00Z", to: "2026-11-30T15:30:00Z", tokens: 2_000),
            run(from: "2026-11-30T15:21:00Z", to: "2026-11-30T15:35:00Z", tokens: 2_100),
            run(from: "2026-11-30T15:21:00Z", to: "2026-11-30T15:35:00Z", tokens: 500,
                project: "/fixture/b"),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture, now: date("2026-11-30T17:00:00Z"), calendar: utcCalendar())

        XCTAssertEqual(result.weekTotal, 3_600)
        XCTAssertEqual(result.weekMessages, 3)
        XCTAssertEqual(result.daySessions, ["2026-11-30": 2])
        XCTAssertEqual(result.todayHours[15].totalTokens, 3_600)
    }

    func testOverlapWithDistinctExecutionIDsStillCountsBothRuns() throws {
        let fixture = try makeFixture(lines: [
            run(from: "2026-11-30T15:00:00Z", to: "2026-11-30T15:30:00Z", tokens: 1_000,
                requestIDs: ["a"]),
            run(from: "2026-11-30T15:15:00Z", to: "2026-11-30T15:40:00Z", tokens: 2_000,
                requestIDs: ["b", "c"]),
            run(from: "2026-11-30T15:20:00Z", to: "2026-11-30T15:41:00Z", tokens: 900,
                requestIDs: ["c"]),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        let result = try QwenCodeUsage.load(
            usageRecordURL: fixture, now: date("2026-11-30T17:00:00Z"), calendar: utcCalendar())

        XCTAssertEqual(result.weekTotal, 3_000)
        XCTAssertEqual(result.weekMessages, 3)
        XCTAssertEqual(result.weekSessions, 1)
    }

    func testMixedCumulativeSnapshotsDoNotRepeatRunTotals() throws {
        let start = "2026-11-30T14:00:00Z"
        let end = "2026-11-30T15:30:00Z"
        let runs = [
            run(from: start, to: end, tokens: 2_000, requestIDs: ["run"]),
            run(from: "2026-11-30T15:35:00Z", to: "2026-11-30T15:45:00Z", tokens: 200,
                requestIDs: ["later"]),
        ]
        let cases: [([String: Any], Int, Int)] = [
            ([:], 2_200, 2),
            (["requestExecutionIds": ["run"]], 2_200, 2),
            (["requestExecutionIds": ["older"]], 3_200, 3),
            (["transcriptRebuild": true, "startTime": milliseconds("2026-11-30T13:00:00Z"),
              "timestamp": milliseconds(start)], 3_200, 3),
        ]
        for (extra, expectedTokens, expectedRequests) in cases {
            let fields: [String: Any] = ["project": "/fixture/a", "startTime": milliseconds(start)]
            let snapshot = record(
                sessionID: "resumed", timestamp: milliseconds(end),
                models: ["qwen-max": model(requests: 1, input: 1_000, output: 0)],
                extra: fields.merging(extra) { _, new in new })
            for lines in [runs + [snapshot], [snapshot] + runs] {
                let fixture = try makeFixture(lines: lines)
                defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
                let result = try QwenCodeUsage.load(
                    usageRecordURL: fixture, now: date("2026-11-30T17:00:00Z"), calendar: utcCalendar())
                XCTAssertEqual(result.weekTotal, expectedTokens, "\(extra)")
                XCTAssertEqual(result.weekMessages, expectedRequests, "\(extra)")
                XCTAssertEqual(result.weekSessions, 1)
            }
        }
    }

    private func run(
        from start: String, to end: String, tokens: Int,
        project: String = "/fixture/a", requestIDs: [String]? = nil
    ) -> String {
        var extra: [String: Any] = [
            "runScoped": true, "startTime": milliseconds(start), "project": project,
        ]
        if let requestIDs { extra["requestExecutionIds"] = requestIDs }
        return record(sessionID: "resumed", timestamp: milliseconds(end),
                      models: ["qwen-max": model(requests: requestIDs?.count ?? 1,
                                                input: tokens, output: 0)], extra: extra)
    }

    private func makeFixture(lines: [String], finalNewline: Bool = true) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenMeter-QwenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("usage_record.jsonl")
        var contents = lines.joined(separator: "\n")
        if finalNewline { contents.append("\n") }
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func record(
        version: Int = 1,
        sessionID: String,
        timestamp: Int64,
        models: [String: [String: Any]],
        extra: [String: Any] = [:]
    ) -> String {
        var value: [String: Any] = [
            "version": version,
            "sessionId": sessionID,
            "timestamp": timestamp,
            "models": models,
        ]
        for (key, item) in extra { value[key] = item }
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    private func model(
        requests: Int,
        input: Int,
        output: Int,
        cached: Int = 0,
        thoughts: Int = 0
    ) -> [String: Any] {
        [
            "requests": requests,
            "inputTokens": input,
            "outputTokens": output,
            "cachedTokens": cached,
            "thoughtsTokens": thoughts,
            "totalTokens": input + output + thoughts,
        ]
    }

    private func milliseconds(_ value: String) -> Int64 {
        Int64(date(value).timeIntervalSince1970 * 1_000)
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
