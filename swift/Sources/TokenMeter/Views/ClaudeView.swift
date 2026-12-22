import SwiftUI
import Charts

// Claude 用量面板：今日用量 + 7 天柱图 + 按模型分布。
// 数据全部来自本地 ~/.claude/projects，刷新即重扫（带缓存）。
struct ClaudeView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.usageNow) private var now
    @Environment(\.sourceUsageRange) private var usageRange
    var onBack: () -> Void
    var onSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                ScopedSourceUsageCard(source: .claude)
                if let error = state.claude.error {
                    SourceReadFailureCard(message: error, showingLastGood: state.claude.result != nil)
                }
                if let r = state.claude.result {
                    if usageRange == nil { todayCard(r) }
                    if usageRange != .day { hoursCard(r) }
                    weekChartCard(r)
                    weekCompareCard(r)
                    if usageRange == nil { modelCard(r) }
                    projectCard(r)
                    SourceRecentActivityCard(source: .claude, claude: r, range: usageRange ?? .week)
                } else if state.claude.loading {
                    SourceStateView(loading: true, message: "正在读取…")
                } else if state.claude.error == nil {
                    SourceStateView(message: "未找到 Claude 本地数据（~/.claude/projects）")
                }
                SourceAPICostCard(source: .claude, liveDayModels: state.claude.result?.dayModels)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .scrollIndicators(.hidden)
        // 命中缓存则秒回，过期才重扫
        .task { await state.loadClaude() }
    }

    private var header: some View {
        SourceDashboardHeader(
            icon: "sparkles",
            title: "Claude Monitor",
            color: Theme.claude,
            process: state.claude.proc,
            refreshing: state.claude.loading,
            onBack: onBack,
            onRefresh: { Task { await state.loadClaude(force: true) } },
            onSettings: onSettings
        )
    }

    // MARK: - 今日
    private func todayCard(_ r: ClaudeUsageResult) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("今日用量", systemImage: "sun.max")
                    .font(.system(size: 12, weight: .semibold))
                let t = r.day(on: DateUtil.key(now))
                HStack(spacing: 0) {
                    SourceMetric(title: "Token", value: (t?.totalTokens).map(Fmt.tokensShort) ?? "—")
                    SourceMetric(title: "请求", value: (t?.messageCount).map(Fmt.int) ?? "—")
                    SourceMetric(
                        title: "缓存命中",
                        value: t?.cacheHitRate.map { Fmt.percent($0) } ?? "—"
                    )
                    SourceMetric(title: "输出", value: (t?.outputTokens).map(Fmt.tokensShort) ?? "—")
                }
                Divider()
                HStack {
                    Text("近 7 天合计 \(Fmt.tokensShort(r.weekTotal)) tokens · \(Fmt.int(r.weekMessages)) 次请求")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: - 今日分时
    private func hoursCard(_ r: ClaudeUsageResult) -> some View {
        SourceHourCard(
            source: .claude,
            bars: (r.hourlyTokens(on: DateUtil.key(now)) ?? [:]).sorted { $0.key < $1.key }.map { .init(hour: $0.key, tokens: $0.value) },
            observedDate: r.days.last?.date,
            color: Theme.claude
        )
    }

    // MARK: - 7|30 天柱图
    private func weekChartCard(_ r: ClaudeUsageResult) -> some View {
        SourceTrendCard(
            source: .claude,
            weekDays: r.days.map { day in
                .init(date: day.date, parts: [
                    ("缓存读取", day.cacheReadTokens, Theme.hit),
                    ("缓存写入", day.cacheCreationTokens, Theme.miss),
                    ("新输入", day.inputTokens, Theme.input),
                    ("输出", day.outputTokens, Theme.response),
                ])
            },
            liveDayModels: r.dayModels, initialRange: usageRange)
    }

    // MARK: - 周趋势（本周 vs 上周）
    private func weekCompareCard(_ r: ClaudeUsageResult) -> some View {
        let c = r.weekCompare
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("独立周对比（本周 vs 上周）", systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                compareRow("Token", Fmt.tokensShort(c.thisTotalTokens),
                           Fmt.tokensShort(c.lastTotalTokens), c.totalChange)
                compareRow("请求", Fmt.int(c.thisMessageCount),
                           Fmt.int(c.lastMessageCount), c.messageChange)
                compareRow("输出", Fmt.tokensShort(c.thisOutputTokens),
                           Fmt.tokensShort(c.lastOutputTokens), c.outputChange)
                // 与总览环比卡/周报同款口径脚注:周一是周起点,本周是截至
                // 今天的部分周,不与滚动 7 天混淆
                Text("日历周口径，本周截至今天")
                    .font(Theme.footnoteFont).foregroundStyle(.secondary)
            }
        }
    }

    // 本周值列定宽，三行的"上周"列才能对齐（数字长短不一）
    private func compareRow(_ title: String, _ cur: String, _ prev: String,
                            _ change: Double?) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 40, alignment: .leading)
            Text(cur)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .frame(width: 52, alignment: .leading)
            Text("上周 \(prev)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            ChangeBadge(change: change)
        }
    }

    // MARK: - 模型分布（7 天窗口）
    private func modelCard(_ r: ClaudeUsageResult) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("模型分布（近 7 天）", systemImage: "cpu")
                    .font(.system(size: 12, weight: .semibold))
                if r.models.isEmpty {
                    Text("暂无数据").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    let maxTotal = max(r.models.first?.totalTokens ?? 0, 1)
                    ForEach(r.models.prefix(5)) { m in
                        barRow(m.model, m.totalTokens, m.messageCount, maxTotal)
                    }
                }
            }
        }
    }

    // MARK: - 项目分布（7 天窗口）
    private func projectCard(_ r: ClaudeUsageResult) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("项目分布（近 7 天）", systemImage: "folder")
                    .font(.system(size: 12, weight: .semibold))
                if r.projects.isEmpty {
                    Text("暂无数据").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    let maxTotal = max(r.projects.first?.totalTokens ?? 0, 1)
                    ForEach(r.projects.prefix(6)) { p in
                        barRow(p.project, p.totalTokens, p.messageCount, maxTotal)
                    }
                }
            }
        }
    }

    private func barRow(_ name: String, _ total: Int, _ count: Int, _ maxTotal: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(Fmt.tokensShort(total)) · \(Fmt.int(count)) 次")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            QuotaBar(progress: Double(total) / Double(maxTotal), tint: Theme.claude)
        }
    }
}
