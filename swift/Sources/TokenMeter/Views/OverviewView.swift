import SwiftUI

// 总览协调器：只负责加载、范围选择和卡片编排。跨来源计算在
// OverviewSnapshot，具体渲染在 OverviewCards，避免继续膨胀成单体 View。
struct OverviewView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.usageNow) private var now
    @EnvironmentObject private var historyReader: HistorySnapshotReader
    let range: UsageHistoryRange
    let sources: [Provider]
    var onSelectRange: ((UsageHistoryRange) -> Void)? = nil
    let onOpenSource: (Provider) -> Void
    // 模型榜下钻：(来源, 模型名) → 7|30|90 天可切的明细页
    var onOpenModel: (HistorySource, String) -> Void = { _, _ in }
    // Skills 榜下钻：所点行 → 近 13 周走势与来源拆解页
    var onOpenSkill: (PersonalSkillRankings.Entry, HistorySource?, [HistorySource]) -> Void = { _, _, _ in }
    var onSettings: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var rangeNamespace
    @State private var subscriptionPlans: [SubscriptionPlan] = []
    @State private var refreshing = false
    private var history: [HistoryStore.DayPoint] { historyReader.snapshot.daily }
    private var modelHistory: [ModelUsageDay] { historyReader.snapshot.models }

    var body: some View {
        let data = snapshot
        let entries = toolEntries(for: data)
        VStack(spacing: 0) {
            topGlassToolbar
            Divider().opacity(0.32)
            ScrollView {
                VStack(spacing: 10) {
                    if let error = historyReader.error ?? state.historyPersistenceError {
                        Card {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(Theme.detailFont)
                                .foregroundStyle(.orange)
                        }
                    }
                    if let tightest = SubscriptionQuotaAlert.tightestWindow(
                        in: subscriptionQuotaSnapshot, now: now
                    ), tightest.needsAttention {
                        tightestQuotaBanner(tightest)
                    }
                    OverviewUsageCard(
                        snapshot: data,
                        range: range,
                        entries: entries,
                        onOpen: onOpenSource,
                        history: data.mergedHistory,
                        participants: Set(sourceSelection.sources),
                        collectionStatuses: collectionStatuses(for: data)
                    )
                    if sources.contains(.deepseek) {
                        OverviewDeepSeekPlatformCard(
                            range: range,
                            tokens: data.deepSeekPlatformTokens,
                            cost: data.deepSeekPlatformCost,
                            balance: state.balance,
                            balanceState: state.balanceState,
                            usageState: state.usageState,
                            historyStartDate: data.deepSeekPlatformHistoryStartDate,
                            availableHistoryDays: data.deepSeekPlatformAvailableHistoryDays,
                            runway: state.balance.flatMap { BalanceRunway.estimate($0, history: history) },
                            onOpen: { onOpenSource(.deepseek) }
                        )
                    }
                    OverviewSubscriptionQuotaCard(
                        snapshot: subscriptionQuotaSnapshot,
                        statuses: subscriptionQuotaStatuses
                    )
                    if data.periodTotal > 0 {
                        OverviewTrendCard(snapshot: data, range: range)
                        OverviewRankingsCard(
                            rankings: data.rankings,
                            skillRankings: data.skillRankings,
                            range: range,
                            coverageNote: data.modelCoverageNote,
                            onOpenModel: onOpenModel,
                            onOpenSkill: onOpenSkill,
                            persisted: data.mergedModelHistory
                        )
                        if data.apiReferenceCost.totalTokens > 0 {
                            Card {
                                DisclosureGroup("费用与订阅明细") {
                                    OverviewAPICostCard(
                                        summary: data.apiReferenceCost,
                                        range: range,
                                        priorSummary: data.priorAPIReferenceCost,
                                        subscriptionValue: data.subscriptionValue,
                                        roiCurve: data.roiCurve,
                                        coverageNote: data.modelCoverageNote,
                                        embeddedInCard: true
                                    )
                                }
                                .font(Theme.cardTitleFont)
                            }
                        }
                        if !sourceSelection.sources.isEmpty {
                            Card {
                                DisclosureGroup("近期请求与事件明细") {
                                    OverviewActivityCard(
                                        enabledSources: sourceSelection.sources,
                                        claude: state.claude.result,
                                        codex: state.codex.result,
                                        kimi: state.kimi.result,
                                        openCode: state.opencode.result,
                                        gemini: state.gemini.result,
                                        antigravity: state.antigravity.result,
                                        range: range,
                                        embeddedInCard: true,
                                        onOpenModel: onOpenModel
                                    )
                                }
                                .font(Theme.cardTitleFont)
                            }
                        }
                        OverviewProfileCard(profile: data.profile, range: range)
                    }
                    if !data.mergedHistory.isEmpty {
                        OverviewHeatmapCard(
                            history: data.mergedHistory,
                            participants: Set(sourceSelection.sources),
                            persisted: data.mergedModelHistory
                        )
                        Card {
                            DisclosureGroup("周期对比") {
                                OverviewCompareCard(
                                    history: data.mergedHistory,
                                    participants: Set(sourceSelection.sources),
                                    embeddedInCard: true
                                )
                            }
                            .font(Theme.cardTitleFont)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.hidden)
        }
        .task {
            subscriptionPlans = ConfigStore.shared.subscriptionPlans
            await loadSources()
        }
    }

    /// 顶部一体化 Liquid Glass 工具栏：收拢品牌标题、时间范围分段胶囊与刷新/设置圆形玻璃按钮，
    /// 固定在滚动区上方，首屏节省约 55pt 纵向空间，滚动到任何位置都可一键切换或刷新。
    private var topGlassToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                SectionIconBadge(
                    icon: "gauge.with.dots.needle.50percent",
                    color: Theme.brand,
                    size: 26,
                    iconSize: 13
                )
                Text("总览")
                    .font(Theme.pageTitleFont)
                    .fixedSize()
            }

            Spacer(minLength: 2)

            // 时间范围分段胶囊：外层 Liquid Glass 容器，选中滑块用清晰实感胶囊避免 glass-in-glass 发浑
            GlassToolbarGroup(spacing: 2) {
                HStack(spacing: 2) {
                    ForEach(Array(UsageHistoryRange.allCases.enumerated()), id: \.element.id) { index, item in
                        let selected = range == item
                        Button {
                            onSelectRange?(item)
                        } label: {
                            Text(item.tabTitle)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(
                                    selected
                                        ? (colorScheme == .dark ? Color.white : Theme.brand)
                                        : Color.secondary
                                )
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(
                                                colorScheme == .dark
                                                    ? Theme.brand.opacity(0.38)
                                                    : Color.white
                                            )
                                            .overlay(
                                                Capsule().strokeBorder(
                                                    colorScheme == .dark
                                                        ? Theme.brand.opacity(0.55)
                                                        : Color.black.opacity(0.06),
                                                    lineWidth: 0.5
                                                )
                                            )
                                            .shadow(
                                                color: colorScheme == .dark
                                                    ? Color.clear : Color.black.opacity(0.07),
                                                radius: 2, y: 1
                                            )
                                            .matchedGeometryEffect(id: "overviewRangeThumb", in: rangeNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.borderless)
                        .focusEffectDisabled()
                        .disabled(onSelectRange == nil)
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .help("\(item.scopeTitle)（⌘\(index + 1)）")
                        .accessibilityValue(selected ? "已选择" : "未选择")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("TokenMeter.Range.\(item.tabTitle)")
                    }
                }
                .padding(3)
                .glassCapsuleChrome()
            }

            Spacer(minLength: 2)

            GlassToolbarGroup(spacing: 6) {
                SourceDashboardIconButton(
                    name: "arrow.clockwise",
                    help: "刷新数据",
                    shortcutHint: "⌘R",
                    refreshing: refreshing
                ) {
                    refreshing = true
                    Task {
                        await loadSources(force: true)
                        await historyReader.refresh(revision: state.historyRevision, force: true, read: {
                            try await state.readPersistedHistory()
                        })
                        refreshing = false
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                SourceDashboardIconButton(
                    name: "gearshape",
                    help: "打开设置",
                    shortcutHint: "⌘,",
                    action: onSettings
                )
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 9)
    }

    /// 任一订阅窗口剩余 ≤25% 或消耗速度预计在重置前耗尽时，在首屏最上方浮出一条紧凑警示条；
    /// 全部健康时不渲染，保持界面安静。
    private func tightestQuotaBanner(_ alert: SubscriptionQuotaAlert.TightestQuota) -> some View {
        let tint: Color = alert.isCritical ? .red : .orange
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: alert.isCritical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("最紧绷额度")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text("\(alert.displayName) · \(alert.periodLabel)")
                        .font(Theme.rowTitleFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if let paceSummary = alert.paceSummary {
                    Text(paceSummary)
                        .font(Theme.footnoteFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Text("\(Int(alert.remainingPercent.rounded()))%")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(colorScheme == .dark ? 0.16 : 0.09),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(colorScheme == .dark ? 0.36 : 0.25), lineWidth: 0.75)
        )
        .accessibilityIdentifier("TokenMeter.TightestQuotaBanner")
    }

    private var sourceSelection: OverviewSourceSelection {
        OverviewSourceSelection(sources: sources.compactMap(\.codingHistorySource))
    }

    private var snapshot: OverviewSnapshot {
        OverviewSnapshot(
            selection: sourceSelection,
            range: range,
            history: range.slice(history),
            streakHistory: history,
            deepSeek: state.usage,
            claude: state.claude.result,
            codex: state.codex.result,
            kimi: state.kimi.result,
            openCode: state.opencode.result,
            gemini: state.gemini.result,
            antigravity: state.antigravity.result,
            copilot: state.copilot.result,
            qwen: state.qwen.result,
            cursor: state.cursor.result,
            modelHistory: modelHistory,
            subscriptionPlans: subscriptionPlans,
            todayKey: DateUtil.key(now)
        )
    }

    private func toolEntries(for snapshot: OverviewSnapshot) -> [OverviewToolEntry] {
        return sources.compactMap { provider in
            guard let source = provider.codingHistorySource else { return nil }
            let status = collectionStatus(for: provider, snapshot: snapshot)
            let tokens = snapshot.periodBySource[source] ?? 0
            guard tokens > 0 || status.phase == .loading || status.phase == .failed else { return nil }
            let detail: String
            switch status.phase {
            case .loading: detail = status.awaitingToday && !status.loading ? "今日尚未刷新" : "正在读取用量…"
            case .failed: detail = status.hasResult ? "读取失败，保留上次成功数据" : (status.error ?? "读取失败")
            case .ready, .unavailable: detail = self.detail(for: provider)
            }
            return OverviewToolEntry(
                provider: provider,
                tokens: tokens > 0 ? tokens : nil,
                detail: detail,
                running: runningState(for: provider)
            )
        }
    }

    private func collectionStatuses(for snapshot: OverviewSnapshot) -> [OverviewSourceCollectionStatus] {
        sources.filter { $0.codingHistorySource != nil }.map { collectionStatus(for: $0, snapshot: snapshot) }
    }

    private func collectionStatus(for provider: Provider, snapshot: OverviewSnapshot) -> OverviewSourceCollectionStatus {
        state.usageCollectionStatus(provider: provider, range: range,
            todayKnown: provider.codingHistorySource.map {
                snapshot.confirmedTodaySources.contains($0)
            } ?? false)
    }

    private func detail(for provider: Provider) -> String {
        switch provider {
        case .deepseek:
            if let balance = state.balance {
                return "余额 \(balance.symbol)\(balance.totalBalance) · 官方平台"
            }
            if state.balanceState == .noKey { return "未配置平台余额凭据" }
            return "官方平台用量与余额"
        case .claude:
            guard let result = state.claude.result else { return state.claude.error ?? "本地用量待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 请求"
        case .codex:
            if let limits = state.codexRateLimits {
                let values = [limits.primary, limits.secondary].compactMap { window -> String? in
                    guard let window else { return nil }
                    guard let remaining = QuotaWindowFreshness.remainingPercent(window, now: now) else {
                        return "\(Self.windowName(window.windowMinutes))额度待刷新"
                    }
                    return "\(Self.windowName(window.windowMinutes))剩余 \(Int(remaining))%"
                }
                if !values.isEmpty { return values.joined(separator: " · ") }
            }
            if let result = state.codex.result {
                return "近 7 天 \(Fmt.int(result.weekSessions)) 会话"
            }
            return state.codex.error ?? "本地用量待加载"
        case .kimi:
            guard let result = state.kimi.result else {
                return state.kimi.error ?? "本地用量待加载"
            }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 请求"
        case .opencode:
            guard let result = state.opencode.result else { return state.opencode.error ?? "本地用量待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 消息"
        case .gemini:
            guard let result = state.gemini.result else { return state.gemini.error ?? "本地用量待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 消息"
        case .antigravity:
            guard let result = state.antigravity.result else { return state.antigravity.error ?? "本地用量待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 轮"
        case .copilot:
            guard let result = state.copilot.result else { return state.copilot.error ?? "已结束会话待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekSkills)) Skills"
        case .qwen:
            guard let result = state.qwen.result else { return state.qwen.error ?? "本地聚合用量待加载" }
            return "近 7 天 \(Fmt.int(result.weekSessions)) 会话 · \(Fmt.int(result.weekMessages)) 请求"
        case .cursor:
            guard let result = state.cursor.result else { return state.cursor.error ?? "订阅周期用量待加载" }
            let plan = result.membership?.uppercased() ?? "订阅周期"
            return "\(plan) · 平台费用 \(Fmt.usd(result.totalCostCents / 100))"
        }
    }

    private func runningState(for provider: Provider) -> Bool? {
        switch provider {
        case .deepseek: return nil
        case .claude: return state.claude.proc.running
        case .codex: return state.codex.proc.running
        case .kimi: return state.kimi.proc.running
        case .opencode: return state.opencode.proc.running
        case .gemini: return state.gemini.proc.running
        case .antigravity: return state.antigravity.proc.running
        case .copilot: return state.copilot.proc.running
        case .qwen: return state.qwen.proc.running
        case .cursor: return state.cursor.proc.running
        }
    }

    private static func windowName(_ minutes: Int) -> String {
        if minutes == 10_080 { return "周" }
        if minutes % 1_440 == 0 { return "\(minutes / 1_440)天" }
        if minutes % 60 == 0 { return "\(minutes / 60)小时" }
        return "\(minutes)分钟"
    }

    private func loadSources(force: Bool = false) async {
        await state.refreshOverview(force: force)
    }

    private var subscriptionQuotaSnapshot: SubscriptionQuotaSnapshot {
        SubscriptionQuotaSnapshot(
            codex: state.codexEnabled ? state.codexRateLimits : nil,
            kimi: state.kimiQuota.result,
            ark: state.arkPlanQuota.result,
            zhipu: state.zhipuQuota.result,
            antigravity: state.antigravityQuota.result,
            kimiObservedAt: state.kimiQuota.succeededAt,
            zhipuObservedAt: state.zhipuQuota.succeededAt,
            now: now
        )
    }

    private var subscriptionQuotaStatuses: [SubscriptionQuotaSourceStatus] {
        [
            .init(
                source: .codex,
                title: "Codex",
                loading: state.codex.loading,
                message: !state.codexEnabled
                    ? "监控源已关闭"
                    : (!CodexUsage.isAvailable
                        ? "未检测到 Codex 本地数据"
                        : (state.codex.error ?? (state.codexLiveQuotaEnabled
                            ? "尚未获得可验证的官方配额快照"
                            : "实时查询已关闭，仅展示本地配额快照"))),
                failed: state.codexEnabled && state.codex.error != nil
            ),
            .init(
                source: .kimiCode,
                title: "Kimi Code",
                loading: state.kimiQuota.loading,
                message: state.kimiQuota.error ?? "尚未获得 Kimi Code 配额快照",
                warning: kimiQuotaWarning,
                failed: state.kimiQuota.error != nil
            ),
            .init(
                source: .ark,
                title: "火山方舟 Agent Plan",
                loading: state.arkPlanQuota.loading,
                message: state.arkPlanQuota.error ?? "未检测到已订阅的 Agent/Coding Plan",
                failed: state.arkPlanQuota.error != nil
            ),
            .init(
                source: .zhipu,
                title: "智谱 GLM",
                loading: state.zhipuQuota.loading,
                message: state.zhipuQuota.error ?? "未配置 API Key，可在设置中添加",
                warning: zhipuQuotaWarning,
                failed: state.zhipuQuota.error != nil
            ),
            .init(
                source: .antigravity,
                title: "Antigravity",
                loading: state.antigravityQuota.loading,
                message: state.antigravityQuota.error ?? "安装并登录 agy CLI 后可查看订阅额度",
                warning: antigravityQuotaWarning,
                failed: state.antigravityQuota.error != nil
                    && state.antigravityQuota.error != AntigravityQuotaError.cliNotFound.errorDescription
            ),
        ]
    }

    private var antigravityQuotaWarning: String? {
        guard state.antigravityQuota.result != nil, let error = state.antigravityQuota.error else {
            return nil
        }
        guard let succeededAt = state.antigravityQuota.succeededAt else { return error }
        let age = max(Int(now.timeIntervalSince(succeededAt) / 60), 0)
        return "\(error) · 上次成功 \(age) 分钟前"
    }

    private var kimiQuotaWarning: String? {
        guard state.kimiQuota.result != nil, let error = state.kimiQuota.error else {
            return nil
        }
        guard let succeededAt = state.kimiQuota.succeededAt else { return error }
        let age = max(Int(now.timeIntervalSince(succeededAt) / 60), 0)
        return "\(error) · 上次成功 \(age) 分钟前"
    }

    private var zhipuQuotaWarning: String? {
        guard state.zhipuQuota.result != nil, let error = state.zhipuQuota.error else {
            return nil
        }
        guard let succeededAt = state.zhipuQuota.succeededAt else { return error }
        let age = max(Int(now.timeIntervalSince(succeededAt) / 60), 0)
        return "\(error) · 上次成功 \(age) 分钟前"
    }
}
