import Foundation
import SwiftUI
import XCTest
@testable import TokenMeter

// 来源页「近 7 天 API 等价」卡的汇总逻辑：按用量当日生效价计价、
// 实时明细覆盖留存同一天、窗口只取最近 7 天、缺价模型不计入金额。
final class SourceAPICostTests: XCTestCase {
    private let today = "2026-09-27"

    private func day(
        _ date: String, source: HistorySource,
        _ models: [String: ModelTokenTally]
    ) -> ModelUsageDay {
        ModelUsageDay(date: date, bySource: [source: SourceDayDetail(models: models)])
    }

    // kimi-k2.6 输出价：2026-09-25 前 $2.44/M，之后 $4/M
    private func summary(
        persisted: [ModelUsageDay], live: [String: [String: ModelTokenTally]]? = nil,
        source: HistorySource = .kimi, todayKey: String? = nil
    ) -> APIReferenceCostSummary? {
        SourceAPICost.summary(
            source: source, liveDayModels: live, persisted: persisted,
            todayKey: todayKey ?? today)
    }

    func testPricesFollowUsageDayNotReferenceDate() throws {
        let result = try XCTUnwrap(summary(persisted: [
            day("2026-09-24", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-26", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ]))
        XCTAssertEqual(result.total, 6.44, accuracy: 0.001)
        XCTAssertEqual(result.coverage, 1)
        XCTAssertEqual(result.modelAmounts.count, 1)
        XCTAssertEqual(result.modelAmounts.first?.model, "kimi-k2.6")
        XCTAssertEqual(result.unpricedModels, [])
    }

    func testUnpricedModelExcludedFromTotalButReported() throws {
        let result = try XCTUnwrap(summary(persisted: [
            day("2026-09-24", source: .kimi, [
                "kimi-k2.6": .init(output: 1_000_000),
                "mystery-model": .init(output: 1_000_000),
            ]),
        ]))
        XCTAssertEqual(result.total, 2.44, accuracy: 0.001)
        XCTAssertEqual(result.coverage, 0.5)
        XCTAssertEqual(result.unpricedModels, ["mystery-model"])
    }

    func testLiveDayModelsOverridePersistedSameDay() throws {
        let result = try XCTUnwrap(summary(
            persisted: [
                day("2026-09-26", source: .kimi, ["kimi-k2.6": .init(output: 2_000_000)]),
            ],
            live: ["2026-09-26": ["kimi-k2.6": .init(output: 1_000_000)]]))
        XCTAssertEqual(result.total, 4.0, accuracy: 0.001)
        XCTAssertEqual(result.totalTokens, 1_000_000)
    }

    func testWindowKeepsOnlyLastSevenDays() throws {
        let result = try XCTUnwrap(summary(persisted: [
            // 窗口外（09-27 往前 7 天 = 09-21..09-27）与未来日都不计入
            day("2026-09-13", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
            day("2026-09-25", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ], live: ["2026-09-28": ["kimi-k2.6": .init(output: 9_000_000)]]))
        XCTAssertEqual(result.total, 4.0, accuracy: 0.001)
    }

    func testNilWhenSourceHasNoWindowDetail() {
        XCTAssertNil(summary(persisted: []))
        // 只有别的来源的明细时，本来源卡隐藏
        XCTAssertNil(summary(persisted: [
            day("2026-09-25", source: .codex, ["gpt-5.5": .init(output: 1_000_000)]),
        ], source: .kimi))
    }

    func testUsageBeforeFirstSnapshotPricedAtFirstSnapshot() throws {
        // 首个价格快照 2026-08-12；更早的用量按这一天的价格参考而不是缺价
        let result = try XCTUnwrap(summary(
            persisted: [
                day("2026-08-10", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            ],
            todayKey: "2026-08-14"))
        XCTAssertEqual(result.total, 2.44, accuracy: 0.001)
        XCTAssertEqual(result.unpricedModels, [])
    }

    func testCNYOfficialPriceConvertedToUSD() throws {
        let result = try XCTUnwrap(summary(persisted: [
            day("2026-09-26", source: .opencode,
                ["doubao-seed-evolving": .init(output: 1_000_000)]),
        ], source: .opencode))
        XCTAssertEqual(result.currency, "USD")
        XCTAssertEqual(result.amounts.first?.currency, "CNY")
        XCTAssertEqual(result.amounts.first?.total ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(result.total, 30 / 6.9, accuracy: 0.001)
    }

    // MARK: - 周|近7天|月 窗口切换（与来源页历史环比卡同口径）

    private var calendar: Calendar {
        var c = Calendar(identifier: .iso8601)
        c.firstWeekday = 2   // 周一起始，与 zh-CN 本地周一致
        return c
    }

    private func summary(
        persisted: [ModelUsageDay], live: [String: [String: ModelTokenTally]]? = nil,
        period: PeriodCompare.Period, todayKey: String
    ) -> APIReferenceCostSummary? {
        SourceAPICost.summary(
            source: .kimi, liveDayModels: live, period: period,
            persisted: persisted, todayKey: todayKey, calendar: calendar)
    }

    // 2026-09-24 是周四：本周 = 09-21..24，近 7 天 = 09-18..24
    func testWeekWindowCutsAtCalendarWeekStart() throws {
        let days = [
            day("2026-09-19", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-24", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ]
        let week = try XCTUnwrap(summary(persisted: days, period: .week, todayKey: "2026-09-24"))
        XCTAssertEqual(week.total, 2.44, accuracy: 0.001)   // 只含本周四那天
        let rolling = try XCTUnwrap(summary(persisted: days, period: .rolling7, todayKey: "2026-09-24"))
        XCTAssertEqual(rolling.total, 4.88, accuracy: 0.001) // 上周六也进滚动窗口
    }

    func testMonthWindowStartsAtFirstOfMonth() throws {
        let days = [
            day("2026-09-05", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-24", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ]
        let month = try XCTUnwrap(summary(persisted: days, period: .month, todayKey: "2026-09-24"))
        XCTAssertEqual(month.total, 4.88, accuracy: 0.001)   // 1 号起整个本月都算
        let week = try XCTUnwrap(summary(persisted: days, period: .week, todayKey: "2026-09-24"))
        XCTAssertEqual(week.total, 2.44, accuracy: 0.001)    // 9/5 在本周之外
    }

    func testMonthMergesLiveAndPersistedDays() throws {
        let result = try XCTUnwrap(summary(
            persisted: [
                day("2026-09-05", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            ],
            live: ["2026-09-23": ["kimi-k2.6": .init(output: 1_000_000)]],
            period: .month, todayKey: "2026-09-24"))
        XCTAssertEqual(result.total, 4.88, accuracy: 0.001)
        XCTAssertEqual(result.totalTokens, 2_000_000)
    }

    func testEmptyPeriodShowsNilSummaryButCardStaysVisible() {
        // 本周还没用过（明细都在上周/更早）：当前档无汇总，但整卡不该消失
        let days = [
            day("2026-09-13", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ]
        XCTAssertNil(summary(persisted: days, period: .week, todayKey: "2026-09-24"))
        XCTAssertTrue(SourceAPICost.everUsed(source: .kimi, liveDayModels: nil, persisted: days))
        XCTAssertFalse(SourceAPICost.everUsed(source: .kimi, liveDayModels: nil, persisted: [
            day("2026-09-13", source: .kimi, [:]),
        ]))
    }

    // MARK: - 上期基期（环比徽标的基期金额）

    func testPriorSummaryWeekUsesPreviousWeek() throws {
        // 今天 09-24 周四：上期 = 上周 09-14..20；本周的 9M 不混入
        let days = [
            day("2026-09-16", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-23", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
        ]
        let prior = try XCTUnwrap(SourceAPICost.priorSummary(
            source: .kimi, liveDayModels: nil, period: .week,
            persisted: days, todayKey: "2026-09-24", calendar: calendar))
        XCTAssertEqual(prior.total, 2.44, accuracy: 0.001)
        XCTAssertEqual(prior.totalTokens, 1_000_000)
    }

    func testPriorSummaryRolling7CoversPriorSevenDays() throws {
        // 今天 09-24：近 7 天的前一期 = 09-11..17；09-13 在内、09-19（本期）不在
        let days = [
            day("2026-09-13", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-19", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
        ]
        let prior = try XCTUnwrap(SourceAPICost.priorSummary(
            source: .kimi, liveDayModels: nil, period: .rolling7,
            persisted: days, todayKey: "2026-09-24", calendar: calendar))
        XCTAssertEqual(prior.total, 2.44, accuracy: 0.001)
    }

    func testPriorSummaryMonthUsesPreviousMonth() throws {
        // 今天 09-24：上期 = 上月整月（08-01..31）；9/2 属本月不混入
        let days = [
            day("2026-08-31", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            day("2026-09-02", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
        ]
        let prior = try XCTUnwrap(SourceAPICost.priorSummary(
            source: .kimi, liveDayModels: nil, period: .month,
            persisted: days, todayKey: "2026-09-24", calendar: calendar))
        XCTAssertEqual(prior.total, 2.44, accuracy: 0.001)
    }

    // MARK: - 逐日金额（来源页 7 天趋势悬停）

    func testDailyValuesPriceEachDayAndSkipUnpricedDays() {
        // 09-24 旧价 $2.44、09-26 新价 $4；缺价日不建条目
        let values = SourceAPICost.dailyValues(
            source: .kimi, liveDayModels: nil,
            persisted: [
                day("2026-09-24", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
                day("2026-09-26", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
                day("2026-09-25", source: .kimi, ["mystery-model": .init(output: 1_000_000)]),
                // 窗口外
                day("2026-09-19", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
            ],
            todayKey: "2026-09-27", calendar: calendar)
        XCTAssertEqual(values.count, 2)
        XCTAssertEqual(values["2026-09-24"] ?? 0, 2.44, accuracy: 0.001)
        XCTAssertEqual(values["2026-09-26"] ?? 0, 4.0, accuracy: 0.001)
        XCTAssertNil(values["2026-09-25"])
    }

    func testDailyValuesWindowDaysCoversThirtyDays() {
        // 30 天档窗口 = 08-29..09-27:08-30 计入;默认 7 天档不计
        let persisted = [
            day("2026-08-30", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            // 30 天窗口之外
            day("2026-08-15", source: .kimi, ["kimi-k2.6": .init(output: 9_000_000)]),
        ]
        let month = SourceAPICost.dailyValues(
            source: .kimi, liveDayModels: nil, persisted: persisted,
            todayKey: "2026-09-27", calendar: calendar, windowDays: 30)
        XCTAssertEqual(month.count, 1)
        XCTAssertEqual(month["2026-08-30"] ?? 0, 2.44, accuracy: 0.001)
        let week = SourceAPICost.dailyValues(
            source: .kimi, liveDayModels: nil, persisted: persisted,
            todayKey: "2026-09-27", calendar: calendar)
        XCTAssertTrue(week.isEmpty)
    }

    // MARK: - 订阅回本（归属来源的月费折算）

    private func subscriptionValue(
        persisted: [ModelUsageDay], plans: [SubscriptionPlan],
        period: PeriodCompare.Period = .week,
        todayKey: String = "2026-09-27"
    ) -> SubscriptionValueSummary? {
        SourceAPICost.subscriptionValue(
            source: .kimi, liveDayModels: nil, period: period, plans: plans,
            persisted: persisted, todayKey: todayKey, calendar: calendar)
    }

    func testSubscriptionValueProratesTaggedPlanOverClampedDays() throws {
        // 今天 09-27 周日：本周 = 09-21..27；明细 09-25 起 → 只摊 3 天，
        // 不拿没明细的 09-21..24 摊订阅费
        let value = try XCTUnwrap(subscriptionValue(
            persisted: [
                day("2026-09-25", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
                day("2026-09-26", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            ],
            plans: [SubscriptionPlan(name: "Kimi 会员", monthlyFee: 138, currency: "CNY", source: .kimi)]))
        XCTAssertEqual(value.monthlyFeeUSD, 20, accuracy: 0.001)
        XCTAssertEqual(value.days, 3)
        XCTAssertEqual(value.apiValueUSD, 8, accuracy: 0.001)
        XCTAssertEqual(value.proratedFeeUSD, 20 * 12.0 / 365 * 3, accuracy: 0.001)
        XCTAssertEqual(value.multiple ?? 0, 8 / (20 * 12.0 / 365 * 3), accuracy: 0.001)
        XCTAssertEqual(SubscriptionValueSummary.multipleText(value.multiple ?? 0), "约 4.1 倍")
        XCTAssertTrue(value.detailText.contains("按 3 天折算"))
    }

    func testSubscriptionValueUsesFullWindowWhenCoveragePredatesIt() throws {
        // 明细早于本周起点：整周 7 天都摊
        let value = try XCTUnwrap(subscriptionValue(
            persisted: [
                day("2026-09-19", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
                day("2026-09-26", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            ],
            plans: [SubscriptionPlan(name: "Kimi 会员", monthlyFee: 138, currency: "CNY", source: .kimi)]))
        XCTAssertEqual(value.days, 7)
        XCTAssertEqual(value.proratedFeeUSD, 20 * 12.0 / 365 * 7, accuracy: 0.001)
        // 本周金额只含 09-26（09-19 在上周）
        XCTAssertEqual(value.apiValueUSD, 4, accuracy: 0.001)
    }

    func testSubscriptionValueNilCases() {
        let days = [
            day("2026-09-25", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
        ]
        // 未归属 / 归属别的来源的订阅：该来源页不显示回本
        XCTAssertNil(subscriptionValue(persisted: days, plans: []))
        XCTAssertNil(subscriptionValue(persisted: days, plans: [
            SubscriptionPlan(name: "Claude Max", monthlyFee: 100),
        ]))
        XCTAssertNil(subscriptionValue(persisted: days, plans: [
            SubscriptionPlan(name: "Claude Max", monthlyFee: 100, source: .claude),
        ]))
        // 归属了订阅但本期没有明细（都在上周）：无金额可言
        XCTAssertNil(subscriptionValue(
            persisted: [
                day("2026-09-16", source: .kimi, ["kimi-k2.6": .init(output: 1_000_000)]),
            ],
            plans: [SubscriptionPlan(name: "Kimi 会员", monthlyFee: 138, currency: "CNY", source: .kimi)]))
    }

    func testSubscriptionValueMultipleTextThreshold() {
        XCTAssertEqual(SubscriptionValueSummary.multipleText(12.34), "约 12 倍")
        XCTAssertEqual(SubscriptionValueSummary.multipleText(9.96), "约 10.0 倍")
        XCTAssertEqual(SubscriptionValueSummary.multipleText(0.7), "约 0.7 倍")
    }

    // MARK: - 缺价模型自报家门

    func testUnpricedNoteCaptionListsAtMostThreeAndFoldsTheRest() {
        XCTAssertNil(UnpricedModelsNote.caption([]))
        XCTAssertEqual(
            UnpricedModelsNote.caption(["preview-coder-x"]),
            "另有 1 个模型缺少参考价，未计入金额：preview-coder-x"
        )
        XCTAssertEqual(
            UnpricedModelsNote.caption(["a", "b", "c"]),
            "另有 3 个模型缺少参考价，未计入金额：a、b、c"
        )
        XCTAssertEqual(
            UnpricedModelsNote.caption(["a", "b", "c", "d"]),
            "另有 4 个模型缺少参考价，未计入金额：a、b、c 等"
        )
    }

    func testUnpricedNoteCopyTextKeepsEveryNameOnePerLine() {
        XCTAssertEqual(UnpricedModelsNote.copyText([]), "")
        XCTAssertEqual(
            UnpricedModelsNote.copyText(["a", "b", "c", "d"]),
            "a\nb\nc\nd"
        )
    }

    @MainActor
    func testSourcePeriodPickersHideClippedLabelAndStayInside420pt() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-03T12:00:00Z"))
        let todayKey = "2026-10-03"
        let state = AppState()
        let history = HistorySnapshotReader.Snapshot(
            daily: [.init(date: todayKey, bySource: [.opencode: 500_000], cost: 0)],
            models: [ModelUsageDay(date: todayKey, bySource: [
                .opencode: .init(models: ["openai/gpt-5": .init(input: 400_000, output: 100_000)], sessions: 1),
            ])]
        )
        let reader = HistorySnapshotReader(initial: history, read: { history })
        let view = ScrollView {
            VStack(spacing: 10) {
                SourceAPICostCard(source: .opencode, liveDayModels: nil, subscriptionPlans: [], roiCurve: [])
                SourceWeekCompareCard(source: .opencode)
            }
            .padding(14)
        }
        .frame(width: Theme.panelWidth, height: Theme.panelHeight, alignment: .top)
        .environment(\.usageNow, now)
        .environmentObject(state)
        .environmentObject(reader)

        let host = NSHostingController(rootView: view)
        let panel = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: Theme.panelHeight)
        let window = NSWindow(contentRect: panel, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = host
        window.setFrame(panel, display: true)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func collectAllAX(_ node: AnyObject) -> [AnyObject] {
            let children = node.accessibilityChildren?() ?? []
            return [node] + children.flatMap { collectAllAX($0 as AnyObject) }
        }

        let expectedIDs = [
            "TokenMeter.Source.APICost.Period",
            "TokenMeter.Source.Compare.Period",
        ]
        func find(_ id: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(id, in: child as AnyObject) { return match }
            }
            return nil
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while (host.view.bounds.width < Theme.panelWidth - 1
               || expectedIDs.contains { find($0, in: host.view) == nil })
              && ContinuousClock.now < deadline {
            if window.frame.size != panel.size { window.setFrame(panel, display: true) }
            host.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(host.view.bounds.width, Theme.panelWidth, accuracy: 1)
        let allAX = collectAllAX(host.view)

        // .labelsHidden() 生效：不应再出现被挤成竖条裁切的「周期」静态文本标签
        let strayPeriodLabels = allAX.filter { node in
            guard node.accessibilityRole?() == .staticText else { return false }
            let value = (node as? NSAccessibilityProtocol)?.accessibilityValue() as? String
            return value == "周期" || node.accessibilityTitle?() == "周期"
        }
        XCTAssertTrue(strayPeriodLabels.isEmpty, "不应渲染外置「周期」静态标签导致窄列裁切")

        let contentBounds = panel.insetBy(dx: 14 - 1, dy: 0)
        for id in expectedIDs {
            let picker = try XCTUnwrap(find(id, in: host.view), id)
            let screenFrame = try XCTUnwrap(picker.accessibilityFrame?(), id)
            let local = host.view.convert(window.convertFromScreen(screenFrame), from: nil)
            XCTAssertFalse(local.isEmpty, id)
            XCTAssertLessThanOrEqual(local.width, 114, "\(id) \(local)")
            XCTAssertTrue(
                local.minX >= contentBounds.minX && local.maxX <= contentBounds.maxX,
                "周期分段器越出 420pt 边距: \(id) \(local)"
            )
        }
    }
}
