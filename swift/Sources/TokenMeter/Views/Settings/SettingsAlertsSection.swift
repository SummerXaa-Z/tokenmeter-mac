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
                    // 多选项走原生菜单，避免在 376pt 窄面板内撑宽页面。
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .help("「最紧绷额度」自动盯全平台剩余最低的订阅窗口；「今日 API 等价」汇总今日已计价参考消耗；「全部」为今日已启用 Coding 来源合计。")
                    .accessibilityIdentifier("TokenMeter.Settings.MenubarInfoMode")
                    menubarPreviewStrip
                }

                Divider()
                HStack(alignment: .center, spacing: 8) {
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
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("系统通知").font(.system(size: 12, weight: .semibold))
                            Text("额度 ≤10%、超阈值或余额过低时提醒")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("推样例") { pushAlertSamples() }
                        .controlSize(.small)
                        .help("发送周报与告警通知样例，点击横幅可验证跳转")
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
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("额度提前耗尽预测").font(.system(size: 12, weight: .semibold))
                        Text("长窗口按当前速率预计耗尽前提醒")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                .help("周、月等长窗口过 20% 后按当前速度外推，预计重置前耗尽时提醒一次；5 小时窗不提醒。")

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
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("每周一用量周报").font(.system(size: 12, weight: .semibold))
                        Text("周一推送上周用量与订阅回本摘要")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                .help("周一至周三上午 9 点后推一条上周摘要；受上方「系统通知」总开关控制，上周无用量则跳过。")
                HStack(spacing: 8) {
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
                    .help("立即推送一条当前周报预览，点击横幅返回总览")
                    Button("导出上周 CSV") { exportLastWeekCSV() }
                        .controlSize(.small)
                        .disabled(!historyReader.canUseSnapshot)
                        .help("与周报同口径：上周周一到周日，末尾附汇总与订阅回本行")
                    Spacer()
                }
                SettingsHistoryAvailabilityLine()
                if historyReader.canUseSnapshot, digestPreview == nil {
                    Text("上周暂无已保存用量")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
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
                }
                .help("达到阈值后图标变橙，达到 1.5 倍变红；通知开启时同步提醒。")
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
