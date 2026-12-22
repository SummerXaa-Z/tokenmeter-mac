import SwiftUI
import Charts

struct AntigravityView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.usageNow) private var now
    @Environment(\.sourceUsageRange) private var usageRange
    var onBack: () -> Void
    var onSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                ScopedSourceUsageCard(source: .antigravity)
                SourceCollectionContent(cache: state.antigravity, emptyMessage: "未找到 Antigravity 本地会话日志") { result in
                    if usageRange == nil { todayCard(result) }
                    if usageRange != .day { hoursCard(result) }
                    weekChartCard(result)
                    if usageRange == nil { modelsCard(result) }
                    SourceRecentActivityCard(
                        source: .antigravity,
                        antigravity: result,
                        range: usageRange ?? .week
                    )
                    privacyCard
                }
                SourceAPICostCard(source: .antigravity, liveDayModels: state.antigravity.result?.dayModels)
                SourceWeekCompareCard(source: .antigravity)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .scrollIndicators(.hidden)
        .task { await state.loadAntigravity() }
    }

    private var header: some View {
        SourceDashboardHeader(
            icon: "atom",
            title: "Antigravity Monitor",
            color: Theme.antigravity,
            process: state.antigravity.proc,
            refreshing: state.antigravity.loading,
            onBack: onBack,
            onRefresh: { Task { await state.loadAntigravity(force: true) } },
            onSettings: onSettings
        )
    }

    private func todayCard(_ result: AntigravityUsageResult) -> some View {
        let today = result.day(on: DateUtil.key(now))
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("今日用量", systemImage: "sun.max")
                    .font(.system(size: 12, weight: .semibold))
                HStack(spacing: 0) {
                    SourceMetric(title: "Token", value: (today?.totalTokens).map(Fmt.tokensShort) ?? "—")
                    SourceMetric(title: "轮次", value: (today?.messageCount).map(Fmt.int) ?? "—")
                    SourceMetric(title: "会话", value: (today?.sessionCount).map(Fmt.int) ?? "—")
                    SourceMetric(
                        title: "缓存命中",
                        value: today?.cacheHitRate.map { Fmt.percent($0) } ?? "—"
                    )
                }
                Divider()
                Text("近 7 天 \(Fmt.tokensShort(result.weekTotal)) tokens · \(Fmt.int(result.weekMessages)) 轮调用 · \(Fmt.int(result.weekSessions)) 个日会话")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func hoursCard(_ result: AntigravityUsageResult) -> some View {
        SourceHourCard(
            source: .antigravity,
            bars: (result.hourlyTokens(on: DateUtil.key(now)) ?? [:])
                .sorted { $0.key < $1.key }
                .map { .init(hour: $0.key, tokens: $0.value) },
            observedDate: result.days.last?.date,
            color: Theme.antigravity
        )
    }

    private func weekChartCard(_ result: AntigravityUsageResult) -> some View {
        SourceTrendCard(
            source: .antigravity,
            weekDays: result.days.map { day in
                .init(date: day.date, parts: [
                    ("缓存读取", day.cachedInputTokens, Theme.hit),
                    ("新输入", day.inputTokens, Theme.input),
                    ("输出", day.outputTokens, Theme.response),
                ])
            },
            liveDayModels: result.dayModels,
            initialRange: usageRange
        )
    }

    private func modelsCard(_ result: AntigravityUsageResult) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("模型分布（近 7 天）", systemImage: "cpu")
                    .font(.system(size: 12, weight: .semibold))
                if result.models.isEmpty {
                    Text("暂无数据").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    let maximum = max(result.models.first?.totalTokens ?? 0, 1)
                    ForEach(result.models.prefix(6)) { model in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(model.model)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(Fmt.tokensShort(model.totalTokens)) · \(Fmt.int(model.messageCount)) 轮")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            QuotaBar(
                                progress: Double(model.totalTokens) / Double(maximum),
                                tint: Theme.antigravity
                            )
                        }
                    }
                }
            }
        }
    }

    private var privacyCard: some View {
        SourcePrivacyCard(text: "仅读取 Antigravity App 与 agy CLI transcript.jsonl 中的步序号、模型、时间和 Token 字段；对话正文、思考过程、工具参数与认证信息不会进入统计结果。订阅额度由总览通过官方 agy usage --json 单独查询。")
    }
}
