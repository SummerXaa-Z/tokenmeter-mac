import SwiftUI

// 总览卡片都是无状态展示组件。跨来源计算统一由 OverviewSnapshot 完成，
// 这里不读取 AppState，也不触发加载或网络请求。
struct OverviewToolEntry: Identifiable {
    let provider: Provider
    let tokens: Int?
    let detail: String
    let running: Bool?
    var id: Provider { provider }
}

struct OverviewUsageCard: View {
    let snapshot: OverviewSnapshot
    let range: UsageHistoryRange
    let entries: [OverviewToolEntry]
    let onOpen: (Provider) -> Void
    // 近 7 天日均上下文只用本机历史;总览未加载完时为空数组,行自动隐藏
    var history: [HistoryStore.DayPoint] = []
    var participants: Set<HistorySource> = []
    var collectionStatuses: [OverviewSourceCollectionStatus] = []
    @Environment(\.colorScheme) private var colorScheme

    /// 近 7 天日均与样本天数:分母是滚动窗与本机留存的交集天数——新装机
    /// 首周不足 7 天时按实际天数折日均(与配额节奏 sampleDays 同纪律),
    /// 否则窗口没攒满就被 /7 摊薄成虚低日均,"今天 vs 日均"徽标会把
    /// 持平的今天错标成暴涨。天数按 mergedHistory 的连续骨架计(任意
    /// 来源的留存日都算观测日),与趋势图 7D 骨架同源。
    static func rollingWeekAverage(
        history: [HistoryStore.DayPoint],
        participants: Set<HistorySource>,
        todayKey: String = DateUtil.today()
    ) -> (average: Int, days: Int) {
        guard let today = DateUtil.date(from: todayKey),
              let windowStart = Calendar.current.date(
                byAdding: .day, value: -6, to: today)
        else { return (0, 0) }
        let startKey = DateUtil.key(windowStart)
        let rolling = PeriodCompare.bySource(
            history, period: .rolling7, participants: participants, today: today)
        let total = rolling.this.values.reduce(0, +)
        let days = min(
            history.filter { $0.date >= startKey && $0.date <= todayKey }.count, 7)
        return (total / max(days, 1), days)
    }

    /// 首页右侧 API 等价金额文本：区分「无明细/全缺价（—）」「部分计价（至少 $X.XX）」
    /// 与「完全计价（$X.XX，含已知零价模型）」。未知价格或缺汇率绝不显示为 $0.00。
    static func referenceAmountText(for cost: APIReferenceCostSummary) -> String {
        guard cost.totalTokens > 0 else { return "—" }
        guard let amount = cost.pricedTotal else { return "—" }
        return (cost.isFullyPriced ? "" : "至少 ") + Fmt.usd(amount)
    }

    var body: some View {
        OverviewSection {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("\(range.scopeTitle) AI Coding 用量")
                        .font(Theme.cardTitleFont)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    if let coverage = snapshot.apiReferenceCost.coverage {
                        if coverage < 0.999 {
                            Text("价格覆盖 \(Int((coverage * 100).rounded()))%")
                                .font(Theme.footnoteFont)
                                .foregroundStyle(.secondary)
                        }
                    } else if snapshot.periodTotal > 0 {
                        Text("暂无参考价")
                            .font(Theme.footnoteFont)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .bottom, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(OverviewSourceCollectionStatus.totalIsUnknown(
                            snapshot.periodTotal, statuses: collectionStatuses
                        ) ? "—" : Fmt.tokensShort(snapshot.periodTotal))
                            .font(Theme.heroFont)
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text("tokens")
                            .font(Theme.detailFont)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("API 等价参考")
                            .font(Theme.footnoteFont).foregroundStyle(.secondary)
                        Text(Self.referenceAmountText(for: snapshot.apiReferenceCost))
                            .font(.system(size: 19, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .help("按模型 Token 和参考单价估算，不是实际账单。缺价模型不计入金额；详情可查看价格来源和订阅费用。")
                }
                .padding(.top, 8)
                if let note = snapshot.modelCoverageNote {
                    Text(note).font(Theme.footnoteFont).foregroundStyle(.secondary)
                        .padding(.top, 5)
                }
                // 1D 档下补一行参照:今天 vs 近 N 天日均,回答"今天算多吗"
                // (N = 窗口与本机留存的交集天数,新装机首周 N<7,标签如实带出)
                let weekAverage = Self.rollingWeekAverage(
                    history: history, participants: participants)
                if range == .day, weekAverage.average > 0 {
                    HStack(spacing: 6) {
                        Text("近 \(weekAverage.days) 天日均 \(Fmt.tokensShort(weekAverage.average))")
                            .font(Theme.detailFont)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        ChangeBadge(
                            change: PeriodCompare.change(
                                this: snapshot.periodTotal, last: weekAverage.average))
                    }
                    .padding(.top, 6)
                }
                if let coverage = range.localCoverageText(
                    historyStartDate: snapshot.historyStartDate,
                    availableDays: snapshot.availableHistoryDays
                ) {
                    Text(coverage)
                        .font(Theme.footnoteFont)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                if let message = OverviewSourceCollectionStatus.message(
                    total: snapshot.periodTotal, statuses: collectionStatuses,
                    hasSelection: !snapshot.selection.sources.isEmpty
                ) {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(collectionStatuses.contains { $0.phase == .failed }
                            ? Color.orange : Color.secondary)
                        .padding(.top, 5)
                }
                if let rate = snapshot.profile.cacheHitRate, snapshot.profile.cachedInputTokens > 0 {
                    VStack(spacing: 5) {
                        QuotaBar(progress: rate, tint: Theme.hit)
                        HStack {
                            Text("缓存 \(Fmt.tokensShort(snapshot.profile.cachedInputTokens))")
                            Spacer()
                            Text("非缓存输入 \(Fmt.tokensShort(snapshot.profile.nonCachedInputTokens))")
                            Spacer()
                            Text("复用 \(Int((rate * 100).rounded()))%")
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                        }
                        .font(Theme.footnoteFont)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 10)
                    .help("按有模型明细的输入 Token 计算，不含 Cursor；不是全部 Token 的缓存占比。")
                }
                if !entries.isEmpty {
                    Divider().opacity(0.24).padding(.top, 10)
                }
                sourceRows(failedEntries)
                if !loadingOnlyEntries.isEmpty {
                    loadingSummaryRow(loadingOnlyEntries)
                        .padding(.top, failedEntries.isEmpty ? 8 : 4)
                }
                if !readyEntries.isEmpty {
                    quickSourceStrip(readyEntries)
                        .padding(.top, 9)
                }
            }
        }
    }

    /// 活跃工具快切胶囊：借鉴 Syrtis / CodexBar，在首页 Hero 卡内直接给出直达各来源页的一键入口，
    /// 无需先展开折叠区；同时保留悬停详情与完整比例条明细折叠。
    @ViewBuilder
    private func quickSourceStrip(_ items: [OverviewToolEntry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WrappingHStack(spacing: 6, rowSpacing: 6) {
                ForEach(items) { entry in
                    Button { onOpen(entry.provider) } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(entry.provider.overviewColor)
                                .frame(width: 6, height: 6)
                            Text(entry.provider.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if entry.running == true {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5, height: 5)
                            }
                            if let tokens = entry.tokens {
                                Text(Fmt.tokensShort(tokens))
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Theme.insetFill(for: colorScheme), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Theme.insetStroke(for: colorScheme), lineWidth: 0.5)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .help("\(entry.provider.rawValue) · \(entry.detail)")
                    .accessibilityIdentifier("TokenMeter.Source.\(entry.provider.rawValue)")
                }
            }
            if items.count > 1 {
                DisclosureGroup("来源占比与会话详情（\(items.count)）") {
                    sourceRows(items, attachAccessibilityID: false)
                }
                .font(Theme.footnoteFont)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var failedEntries: [OverviewToolEntry] {
        entries.filter { entry in
            collectionStatuses.contains { $0.provider == entry.provider && $0.phase == .failed }
        }
    }

    private var loadingOnlyEntries: [OverviewToolEntry] {
        entries.filter { entry in
            entry.tokens == nil && collectionStatuses.contains {
                $0.provider == entry.provider && $0.phase == .loading
            }
        }
    }

    private var readyEntries: [OverviewToolEntry] {
        entries.filter { entry in
            !failedEntries.contains { $0.id == entry.id }
                && !loadingOnlyEntries.contains { $0.id == entry.id }
        }
    }

    private func loadingSummaryRow(_ items: [OverviewToolEntry]) -> some View {
        let names = items.map(\.provider.rawValue).joined(separator: "、")
        return HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text("正在刷新 \(items.count) 个来源…")
                .font(Theme.footnoteFont)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .help("正在读取：\(names)")
    }

    private func sourceRows(_ items: [OverviewToolEntry], attachAccessibilityID: Bool = true) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
            if index > 0 { Divider().opacity(0.32) }
            let row = Button { onOpen(entry.provider) } label: {
                HStack(spacing: 9) {
                    Image(systemName: entry.provider.overviewIcon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(entry.provider.overviewColor)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(entry.provider.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                            if let running = entry.running {
                                Circle()
                                    .fill(running ? Color.green : Color.secondary.opacity(0.35))
                                    .frame(width: 5, height: 5)
                            }
                        }
                        Text(entry.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let tokens = entry.tokens {
                        QuotaBar(progress: snapshot.periodTotal > 0 ? Double(tokens) / Double(snapshot.periodTotal) : 0,
                                 tint: entry.provider.overviewColor)
                            .frame(width: 60)
                        Text(Fmt.tokensShort(tokens))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(entry.provider.overviewColor)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .hoverHighlight()
            }
            .buttonStyle(.borderless)
            if attachAccessibilityID {
                row.accessibilityIdentifier("TokenMeter.Source.\(entry.provider.rawValue)")
            } else {
                row
            }
        }
    }
}
