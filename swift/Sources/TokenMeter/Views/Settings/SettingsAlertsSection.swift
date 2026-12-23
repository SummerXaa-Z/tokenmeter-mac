import SwiftUI

struct SettingsAlertsSection: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject private var historyReader: HistorySnapshotReader
    @Environment(\.usageNow) private var now
    @ObservedObject var interaction: SettingsAlertsInteraction
    private let store = ConfigStore.shared

    // MARK: - 菜单栏与提醒

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("菜单栏显示", systemImage: "menubar.rectangle")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("菜单栏显示", selection: Binding(
                        get: { state.menubarInfoMode },
                        set: { state.setMenubarInfoMode($0) }
                    )) {
                        Text("关闭").tag("off")
                        Text("最紧绷额度").tag("tightest")
                        Text("今日 API 等价").tag("today_cost")
                        Text("全部").tag("all")
                        Text("Claude + Codex").tag("total")
                        Text("Claude").tag("claude")
                        Text("Codex 额度").tag("codex")
                    }
                    // 多选项走原生菜单，避免在 420pt 窄面板内撑宽页面。
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityIdentifier("TokenMeter.Settings.MenubarInfoMode")
                    menubarPreviewStrip
                    Text("「最紧绷额度」自动盯全平台剩余最低的订阅窗口；「今日 API 等价」按公开参考价汇总今日已计价消耗（缺价不按 $0 计算）；「全部」为今日所有已启用 Coding 来源合计。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                Toggle(isOn: Binding(
                    get: { interaction.notificationsOn },
                    set: { value in
                        store.notificationsEnabled = value
                        interaction.notificationsOn = value
                        Notifier.requestAuthorizationIfEnabled(value)
                        NotificationCenter.default.post(
                            name: .statusRefreshRequested,
                            object: nil
                        )
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("系统通知").font(.system(size: 12, weight: .semibold))
                        Text("Codex / Kimi / 智谱 / 方舟 / Antigravity 额度 ≤10%、Claude 超阈值或 DeepSeek 余额过低时，仅在越线时提醒一次")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("推样例立即发送周报与各告警样例（id 与真实通知同键），点横幅验证各自跳转，通知中心按组折叠。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("推样例") { pushAlertSamples() }
                        .controlSize(.small)
                }
                if !interaction.samplePushStatus.isEmpty {
                    Text(interaction.samplePushStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Divider()
                Toggle(isOn: Binding(
                    get: { interaction.quotaPaceAlertOn },
                    set: { value in
                        store.quotaPaceAlertEnabled = value
                        interaction.quotaPaceAlertOn = value
                        NotificationCenter.default.post(
                            name: .statusRefreshRequested,
                            object: nil
                        )
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("额度提前耗尽预测").font(.system(size: 12, weight: .semibold))
                        Text("周、月等长窗口按当前速度会在重置前用完时提醒一次，窗口过 20% 后才判断；5 小时窗不提醒")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }

                Divider()
                let digestPreview = historyReader.canUseSnapshot ? WeeklyDigest.message(
                    historyReader.snapshot.daily,
                    participants: WeeklyDigest.participants(store),
                    modelDays: historyReader.snapshot.models,
                    plans: store.subscriptionPlans) : nil
                Toggle(isOn: Binding(
                    get: { store.weeklyDigestEnabled },
                    set: { store.weeklyDigestEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("每周一用量周报").font(.system(size: 12, weight: .semibold))
                        Text("周一至周三上午 9 点后推一条上周摘要：合计、环比、主力来源、API 等价金额与订阅回本倍数；上周没有用量则跳过")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("受上方「系统通知」总开关控制；预览立即推一条当前内容，点击横幅回总览。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("预览") {
                        guard historyReader.canUseSnapshot, let digestPreview else {
                            showSampleStatus(historyReader.unavailableMessage)
                            return
                        }
                        Notifier.send(
                            id: Notifier.weeklyDigestID(
                                forWeek: WeeklyDigest.summarizedWeekKey()),
                            title: digestPreview.title, body: digestPreview.body)
                        showSampleStatus("已推周报预览（当前内容）")
                    }
                    .controlSize(.small)
                    .disabled(digestPreview == nil)
                }
                HStack {
                    Button("导出上周 CSV") { exportLastWeekCSV() }
                        .controlSize(.small)
                        .disabled(!historyReader.canUseSnapshot)
                    Text("与周报同口径：上周周一到周日，末尾同样附汇总与订阅回本行")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
                SettingsHistoryAvailabilityLine()
                if historyReader.canUseSnapshot, digestPreview == nil {
                    Text("上周没有已保存用量，暂无周报预览。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !interaction.digestExportStatus.isEmpty {
                    Text(interaction.digestExportStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Claude 日用量阈值")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("Claude 日用量阈值", selection: Binding(
                        get: { state.claudeDailyLimitM },
                        set: { state.setClaudeDailyLimit($0) }
                    )) {
                        Text("关").tag(0)
                        Text("100M").tag(100)
                        Text("300M").tag(300)
                        Text("500M").tag(500)
                        Text("1000M").tag(1000)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text("达到阈值后图标变橙，达到 1.5 倍变红；通知开启时同步提醒。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .disabled(!state.claudeEnabled || !ClaudeUsage.isAvailable)

                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("DeepSeek 余额提醒")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("DeepSeek 余额提醒", selection: Binding(
                        get: { interaction.balanceAlert },
                        set: {
                            store.deepseekBalanceAlertThreshold = $0
                            interaction.balanceAlert = $0
                            NotificationCenter.default.post(
                                name: .statusRefreshRequested,
                                object: nil
                            )
                        }
                    )) {
                        Text("关").tag(0)
                        Text("¥20").tag(20)
                        Text("¥50").tag(50)
                        Text("¥100").tag(100)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        }
    }

    private var menubarPreviewStrip: some View {
        let preview = menubarPreview
        return InsetSurface(padding: 7) {
            HStack(spacing: 8) {
                Text("菜单栏预览")
                    .font(Theme.footnoteFont)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: preview.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(preview.tint)
                    if let text = preview.text {
                        Text(text)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: Capsule())
            }
        }
    }

    private var menubarPreview: (symbol: String, text: String?, tint: Color) {
        let quotaSnapshot = SubscriptionQuotaSnapshot(
            codex: state.codexEnabled ? state.codexRateLimits : nil,
            kimi: state.kimiQuota.result,
            ark: state.arkPlanQuota.result,
            zhipu: state.zhipuQuota.result,
            antigravity: state.antigravityQuota.result,
            now: now
        )
        let tightest = SubscriptionQuotaAlert.tightestWindow(in: quotaSnapshot, now: now)
        let symbol = SubscriptionQuotaAlert.statusGaugeSymbol(remainingPercent: tightest?.remainingPercent)
        let tint: Color
        if let remaining = tightest?.remainingPercent {
            if SubscriptionQuotaAlert.isCritical(remaining) { tint = .red }
            else if SubscriptionQuotaAlert.isWarn(remaining) { tint = .orange }
            else { tint = .primary }
        } else {
            tint = .primary
        }
        let todayKey = DateUtil.key(now)
        switch state.menubarInfoMode {
        case "off":
            return (symbol, nil, tint)
        case "tightest":
            return (symbol, tightest.map { "\(Int($0.remainingPercent.rounded()))%" } ?? "—", tint)
        case "codex":
            let codexRem = state.codexRateLimits.flatMap {
                SubscriptionQuotaAlert.codexWorstRemainingPercent($0, now: now)
            }
            return (symbol, codexRem.map { "\(Int($0.rounded()))%" } ?? "—", tint)
        case "claude":
            let tokens = state.claude.result?.dailyTokens(on: todayKey) ?? 0
            return (symbol, Fmt.tokensShort(tokens), tint)
        case "total":
            let claude = state.claude.result?.dailyTokens(on: todayKey) ?? 0
            let codex = state.codex.result?.dailyTokens(on: todayKey) ?? 0
            return (symbol, Fmt.tokensShort(claude + codex), tint)
        case "today_cost":
            let enabled = SourceCatalog.codingAgentSources.filter { state.isSourceEnabled($0) }
            let daySnap = OverviewSnapshot(
                selection: .init(sources: enabled),
                range: .day,
                history: UsageHistoryRange.day.slice(historyReader.snapshot.daily),
                streakHistory: historyReader.snapshot.daily,
                deepSeek: nil,
                claude: state.claude.result,
                codex: state.codex.result,
                kimi: state.kimi.result,
                openCode: state.opencode.result,
                gemini: state.gemini.result,
                antigravity: state.antigravity.result,
                copilot: state.copilot.result,
                qwen: state.qwen.result,
                cursor: state.cursor.result,
                modelHistory: historyReader.snapshot.models,
                todayKey: todayKey
            )
            return (symbol, SubscriptionQuotaAlert.menubarCostText(summary: daySnap.apiReferenceCost), tint)
        default: // "all"
            let allTokens = [
                state.claude.result?.dailyTokens(on: todayKey) ?? 0,
                state.codex.result?.dailyTokens(on: todayKey) ?? 0,
                state.kimi.result?.dailyTokens(on: todayKey) ?? 0,
                state.opencode.result?.dailyTokens(on: todayKey) ?? 0,
                state.gemini.result?.dailyTokens(on: todayKey) ?? 0,
                state.antigravity.result?.dailyTokens(on: todayKey) ?? 0,
                state.copilot.result?.dailyTokens(on: todayKey) ?? 0,
                state.qwen.result?.dailyTokens(on: todayKey) ?? 0,
                state.cursor.result?.dailyTokens(on: todayKey) ?? 0,
            ].reduce(0, +)
            return (symbol, Fmt.tokensShort(allTokens), tint)
        }
    }

    private func pushAlertSamples() {
        let samples = Notifier.alertSamples()
        for sample in samples {
            Notifier.send(id: sample.id, title: sample.title, body: sample.body)
        }
        showSampleStatus(Notifier.samplePushSummary(for: samples))
    }

    /// 推样例/预览的行内反馈：文案 + 推送时刻，点了有没有生效一眼可查
    private func showSampleStatus(_ text: String) {
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        interaction.samplePushStatus = "\(text) · \(time.string(from: Date()))"
    }

    private func exportLastWeekCSV() {
        guard let range = UsageCSVExport.lastWeekWindow() else {
            interaction.digestExportStatus = "无法确定上周的日期范围"
            return
        }
        if let status = SettingsUsageCSVExporter.run(reader: historyReader, plans: store.subscriptionPlans, range: range) {
            interaction.digestExportStatus = status
        }
    }


}
