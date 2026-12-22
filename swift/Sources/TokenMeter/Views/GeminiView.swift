import SwiftUI
import Charts

struct GeminiView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.usageNow) private var now
    @Environment(\.sourceUsageRange) private var usageRange
    var onBack: () -> Void
    var onSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                ScopedSourceUsageCard(source: .gemini)
                SourceCollectionContent(cache: state.gemini, emptyMessage: "未找到 Gemini CLI 本地数据") { result in
                    if usageRange == nil { todayCard(result) }
                    if usageRange != .day { hoursCard(result) }
                    weekChartCard(result)
                    if usageRange == nil { modelsCard(result) }
                    SourceRecentActivityCard(source: .gemini, gemini: result, range: usageRange ?? .week)
                    privacyCard
                }
                SourceAPICostCard(source: .gemini, liveDayModels: state.gemini.result?.dayModels)
                SourceWeekCompareCard(source: .gemini)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .scrollIndicators(.hidden)
        .task { await state.loadGemini() }
    }

    private var header: some View {
        SourceDashboardHeader(
            icon: "sparkle.magnifyingglass",
            title: "Gemini CLI Monitor",
            color: Theme.gemini,
            process: state.gemini.proc,
            refreshing: state.gemini.loading,
            onBack: onBack,
            onRefresh: { Task { await state.loadGemini(force: true) } },
            onSettings: onSettings
        )
    }

    private func todayCard(_ result: GeminiUsageResult) -> some View {
        let today = result.day(on: DateUtil.key(now))
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("今日用量", systemImage: "sun.max")
                    .font(.system(size: 12, weight: .semibold))
                HStack(spacing: 0) {
                    SourceMetric(title: "Token", value: (today?.totalTokens).map(Fmt.tokensShort) ?? "—")
                    SourceMetric(title: "消息", value: (today?.messageCount).map(Fmt.int) ?? "—")
                    SourceMetric(title: "会话", value: (today?.sessionCount).map(Fmt.int) ?? "—")
                    SourceMetric(
                        title: "缓存命中",
                        value: today?.cacheHitRate.map { Fmt.percent($0) } ?? "—"
                    )
                }
                Divider()
                Text("近 7 天 \(Fmt.tokensShort(result.weekTotal)) tokens · \(Fmt.int(result.weekMessages)) 条 Gemini 消息 · \(Fmt.int(result.weekSessions)) 个日会话")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func hoursCard(_ result: GeminiUsageResult) -> some View {
        SourceHourCard(
            source: .gemini,
            bars: (result.hourlyTokens(on: DateUtil.key(now)) ?? [:]).sorted { $0.key < $1.key }.map { .init(hour: $0.key, tokens: $0.value) },
            observedDate: result.days.last?.date,
            color: Theme.gemini
        )
    }

    private func weekChartCard(_ result: GeminiUsageResult) -> some View {
        SourceTrendCard(
            source: .gemini,
            weekDays: result.days.map { day in
                .init(date: day.date, parts: [
                    ("缓存读取", day.cachedInputTokens, Theme.hit),
                    ("新输入", day.inputTokens, Theme.input),
                    ("输出", day.outputTokens, Theme.response),
                    ("推理", day.reasoningTokens, Theme.miss),
                ])
            },
            liveDayModels: result.dayModels, initialRange: usageRange)
    }

    private func modelsCard(_ result: GeminiUsageResult) -> some View {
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
                                Text("\(Fmt.tokensShort(model.totalTokens)) · \(Fmt.int(model.messageCount)) 条")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            QuotaBar(progress: Double(model.totalTokens) / Double(maximum), tint: Theme.gemini)
                        }
                    }
                }
            }
        }
    }

    private var privacyCard: some View {
        SourcePrivacyCard(text: "仅解码 session 中的消息 ID、模型、时间和 Token 字段；对话、工具参数、代码与思考内容不会进入统计结果。")
    }
}
