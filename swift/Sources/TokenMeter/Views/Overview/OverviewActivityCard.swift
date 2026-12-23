import SwiftUI

// 近期本地请求 / 用量事件明细卡：纯展示 + 内存筛选 + CSV 导出。
// 所有筛选控件采用原生 Menu，在 420pt 菜单栏面板内自动截断不撑宽；
// 时间展示直接格式化记录时间戳，不引入活钟 Date()，保持离屏渲染确定性。
struct OverviewActivityCard: View {
    let enabledSources: [HistorySource]
    let claude: ClaudeUsageResult?
    let codex: CodexUsageResult?
    let kimi: KimiUsageResult?
    let openCode: OpenCodeUsageResult?
    let gemini: GeminiUsageResult?
    let antigravity: AntigravityUsageResult?
    let range: UsageHistoryRange
    let lockedSource: HistorySource?
    let embeddedInCard: Bool
    var onOpenModel: ((HistorySource, String) -> Void)? = nil
    var previewExportStatus: String? = nil

    @Environment(\.usageNow) private var now
    @State private var filter: LocalUsageActivity.Filter
    @State private var showAllRows = false
    @State private var exportStatus: String?

    private static let collapsedLimit = 8
    private static let expandedLimit = 50

    private static let rowTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    init(
        enabledSources: [HistorySource],
        claude: ClaudeUsageResult? = nil,
        codex: CodexUsageResult? = nil,
        kimi: KimiUsageResult? = nil,
        openCode: OpenCodeUsageResult? = nil,
        gemini: GeminiUsageResult? = nil,
        antigravity: AntigravityUsageResult? = nil,
        range: UsageHistoryRange = .week,
        lockedSource: HistorySource? = nil,
        embeddedInCard: Bool = false,
        initialFilter: LocalUsageActivity.Filter = .init(),
        onOpenModel: ((HistorySource, String) -> Void)? = nil,
        previewExportStatus: String? = nil
    ) {
        self.enabledSources = enabledSources
        self.claude = claude
        self.codex = codex
        self.kimi = kimi
        self.openCode = openCode
        self.gemini = gemini
        self.antigravity = antigravity
        self.range = range
        self.lockedSource = lockedSource
        self.embeddedInCard = embeddedInCard
        self.onOpenModel = onOpenModel
        var resolved = initialFilter
        if let lockedSource { resolved.source = lockedSource }
        _filter = State(initialValue: resolved)
        _exportStatus = State(initialValue: previewExportStatus)
        self.previewExportStatus = previewExportStatus
    }

    private func hasUserFilter(_ active: LocalUsageActivity.Filter) -> Bool {
        if lockedSource != nil {
            return active.upstreamProvider != nil || active.model != nil
        }
        return active.isActive
    }

    private var snapshot: LocalUsageActivity.Snapshot {
        LocalUsageActivity.build(
            enabledSources: enabledSources,
            claude: claude,
            codex: codex,
            kimi: kimi,
            openCode: openCode,
            gemini: gemini,
            antigravity: antigravity,
            filter: filter,
            range: range,
            todayKey: DateUtil.key(now)
        )
    }

    var body: some View {
        let data = snapshot
        let limit = showAllRows ? Self.expandedLimit : Self.collapsedLimit
        let visibleItems = Array(data.items.prefix(limit))

        let content = VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Label(
                    lockedSource == .codex ? "近期事件增量" : (lockedSource == nil ? "本地近期请求 / 事件" : "近期请求明细"),
                    systemImage: "list.bullet.rectangle"
                )
                    .font(Theme.cardTitleFont)
                Spacer(minLength: 4)
                if hasUserFilter(data.filter) {
                    Button("重置") {
                        filter = .init(source: lockedSource)
                        showAllRows = false
                    }
                    .buttonStyle(.borderless)
                    .font(Theme.footnoteFont)
                    .foregroundStyle(Theme.brand)
                    .frame(minHeight: Theme.minimumControlSize)
                    .accessibilityIdentifier("TokenMeter.Activity.ResetFilter")
                }
                DashboardExportButton(
                    help: "导出当前筛选后的本地近期明细 CSV（附口径与缺价说明）",
                    disabled: data.items.isEmpty
                ) {
                    exportCSV(data)
                }
                .accessibilityLabel("导出近期明细 CSV")
            }

            if !data.allItems.isEmpty {
                filterRow(data)
                summaryStrip(data)
            }

            if visibleItems.isEmpty {
                emptyState(data)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().opacity(0.35) }
                        activityRowContainer(item, index: index)
                    }
                }
                if data.items.count > Self.collapsedLimit {
                    let shown = min(data.items.count, Self.expandedLimit)
                    Button {
                        showAllRows.toggle()
                    } label: {
                        Text(showAllRows
                             ? "收起列表"
                             : "展开更多（最多显示 \(shown) / \(Fmt.int(data.items.count)) 条）")
                            .font(Theme.footnoteFont)
                            .foregroundStyle(Theme.brand)
                            .frame(maxWidth: .infinity, minHeight: Theme.minimumControlSize)
                    }
                    .buttonStyle(.borderless)
                }
            }

            footnotes(data)
            ExportFeedbackLine(status: exportStatus ?? previewExportStatus)
        }

        Group {
            if embeddedInCard {
                content.padding(.top, 6)
            } else {
                OverviewSection { content }
            }
        }
    }

    private func filterRow(_ data: LocalUsageActivity.Snapshot) -> some View {
        WrappingHStack(spacing: 6, rowSpacing: 4) {
            if lockedSource == nil {
                Picker("来源", selection: Binding<HistorySource?>(
                    get: { data.filter.source },
                    set: { next in
                        filter.source = next
                        filter.upstreamProvider = nil
                        filter.model = nil
                    }
                )) {
                    Text("全部来源").tag(HistorySource?.none)
                    ForEach(data.availableSources, id: \.self) { source in
                        Text(source.overviewName).tag(HistorySource?.some(source))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 120, alignment: .leading)
                .accessibilityLabel("按来源筛选明细")
                .accessibilityIdentifier("TokenMeter.Activity.SourceFilter")
            }

            if !data.availableUpstreamProviders.isEmpty {
                Picker("供应商", selection: Binding<String?>(
                    get: { data.filter.upstreamProvider },
                    set: { next in
                        filter.upstreamProvider = next
                        filter.model = nil
                    }
                )) {
                    Text("全部供应商").tag(String?.none)
                    ForEach(data.availableUpstreamProviders, id: \.self) { provider in
                        Text(provider).tag(String?.some(provider))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 130, alignment: .leading)
                .accessibilityLabel("按上游供应商筛选明细")
                .accessibilityIdentifier("TokenMeter.Activity.ProviderFilter")
            }

            if !data.availableModels.isEmpty {
                Picker("模型", selection: Binding<String?>(
                    get: { data.filter.model },
                    set: { filter.model = $0 }
                )) {
                    Text("全部模型").tag(String?.none)
                    ForEach(data.availableModels, id: \.self) { model in
                        Text(model).tag(String?.some(model))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 160, alignment: .leading)
                .accessibilityLabel("按模型筛选明细")
                .accessibilityIdentifier("TokenMeter.Activity.ModelFilter")
            }
        }
    }

    private func summaryStrip(_ data: LocalUsageActivity.Snapshot) -> some View {
        InsetSurface(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                if let scopeNote = data.sampleScopeNote(rangeTitle: range.scopeTitle) {
                    HStack(alignment: .top, spacing: 4) {
                        Image(systemName: "info.circle")
                            .font(Theme.footnoteFont)
                            .foregroundStyle(.orange)
                        Text(scopeNote)
                            .font(Theme.footnoteFont)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 0) {
                    metric(data.isPartialSample ? "样本记录" : "明细记录", Fmt.int(data.items.count))
                    metric(data.isPartialSample ? "样本 Token" : "明细 Token", Fmt.tokensShort(data.totalTokens))
                    metric("缓存复用", data.cacheHitRate.map { Fmt.percent($0 * 100) } ?? "—")
                    metric("API 等价", LocalUsageActivity.summaryCostText(data.costSummary))
                }
                HStack(spacing: 4) {
                    Text(data.countSummaryText)
                    if data.costSummary.totalTokens > 0, !data.costSummary.isFullyPriced {
                        Text("· 价格覆盖 \(Int(((data.costSummary.coverage ?? 0) * 100).rounded()))%（缺价未计）")
                    }
                }
                .font(Theme.footnoteFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(title)
                .font(Theme.footnoteFont)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func activityRowContainer(_ item: LocalUsageActivityItem, index: Int) -> some View {
        if let onOpenModel {
            Button {
                onOpenModel(item.source, item.model)
            } label: {
                activityRow(item, showChevron: true)
                    .contentShape(Rectangle())
                    .hoverHighlight()
            }
            .buttonStyle(.borderless)
            .help("查看 \(item.model) 在 \(item.source.overviewName) 下的历史与费用明细")
            .accessibilityHint("打开该模型明细")
            .accessibilityIdentifier("TokenMeter.Activity.Row.\(index)")
        } else {
            activityRow(item, showChevron: false)
        }
    }

    private func activityRow(_ item: LocalUsageActivityItem, showChevron: Bool) -> some View {
        let cost = LocalUsageActivity.referenceCost(for: item)
        let costText = LocalUsageActivity.compactCostText(cost)
        let isUnpriced = cost == .unpriced

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(item.source.overviewColor)
                    .frame(width: 6, height: 6)
                Text(Self.rowTimeFormatter.string(from: item.timestamp))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Text(item.model)
                    .font(Theme.rowTitleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let provider = item.upstreamProvider {
                    badge(provider, tint: .secondary, maxWidth: 110)
                }
                if item.granularity == .eventDelta {
                    badge("增量", tint: .secondary)
                }
                Spacer(minLength: 4)
                Text(costText)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isUnpriced ? Color.secondary : Color.primary)
                    .fixedSize()
                    .help(costHelpText(cost))
                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }

            HStack(spacing: 4) {
                Text(item.source.overviewName)
                    .foregroundStyle(item.source.overviewColor)
                Text("·")
                Text(tokenBreakdownText(item))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.footnoteFont)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private func badge(_ text: String, tint: Color, maxWidth: CGFloat? = nil) -> some View {
        let base = Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
        return Group {
            if let maxWidth {
                base.frame(maxWidth: maxWidth)
            } else {
                base.fixedSize()
            }
        }
    }

    private func tokenBreakdownText(_ item: LocalUsageActivityItem) -> String {
        var parts = ["合计 \(Fmt.tokensShort(item.totalTokens))"]
        if item.tally.input > 0 { parts.append("新输入 \(Fmt.tokensShort(item.tally.input))") }
        if item.tally.cached > 0 { parts.append("缓存 \(Fmt.tokensShort(item.tally.cached))") }
        if item.tally.cacheWrite > 0 { parts.append("写缓存 \(Fmt.tokensShort(item.tally.cacheWrite))") }
        let out = item.tally.output + item.tally.reasoning
        if out > 0 { parts.append("输出 \(Fmt.tokensShort(out))") }
        if let native = item.nativeEstimatedCostUSD {
            parts.append("原生估算 \(LocalUsageActivity.nativeEstimatedCostText(native))")
        }
        return parts.joined(separator: " · ")
    }

    private func costHelpText(_ cost: LocalUsageActivity.CostStatus) -> String {
        switch cost {
        case .unpriced:
            return "该模型在用量当日无生效公开参考价（或缺少汇率），不按 $0.00 计算。"
        case .priced(_, let isKnownZero):
            if isKnownZero {
                return "内置价格快照中该模型单价为 $0（已知零价），非缺价。"
            }
            return "按用量当日生效公开 API 单价估算，仅作参考，不是平台账单。"
        }
    }

    private func emptyState(_ data: LocalUsageActivity.Snapshot) -> some View {
        Text(data.allItems.isEmpty
             ? "\(range.scopeTitle)暂无可验证的本地逐请求或事件明细。"
             : "当前筛选条件下没有匹配记录。")
            .font(Theme.detailFont)
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
    }

    private func footnotes(_ data: LocalUsageActivity.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("来自本机近 7 天会话日志（每源最近 \(LocalUsageActivity.perSourceLimit) 条），仅作参考估算，不是平台账单或代理请求日志（不含延迟与 HTTP 状态码）；完整期间总量与小时图以上方总览和来源页为准。")
            if !data.aggregateOnlySources.isEmpty {
                let names = data.aggregateOnlySources.map(\.overviewName).joined(separator: "、")
                Text("\(names) 仅提供汇总数据，不进入逐请求明细。")
            }
            if !data.nonAuthoritativeSources.isEmpty {
                let names = data.nonAuthoritativeSources.map(\.overviewName).joined(separator: "、")
                Text("\(names) 最近一次扫描存在读取错误，未纳入明细。")
            }
            if data.availableUpstreamProviders.isEmpty {
                Text("当前已采集来源的本地日志未记录上游供应商字段，不从模型名猜测。")
            } else if lockedSource == .opencode {
                Text("上游供应商来自 OpenCode 本地库显式记录。")
            } else {
                Text("上游供应商仅 OpenCode 本地库显式记录，其余来源保持留空。")
            }
        }
        .font(Theme.footnoteFont)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func exportCSV(_ data: LocalUsageActivity.Snapshot) {
        let todayKey = DateUtil.key(now)
        let outcome = LocalTextExportPresenter.shared.export(
            title: "导出近期本地明细 CSV",
            filename: LocalUsageActivity.suggestedFilename(filter: data.filter, todayKey: todayKey)
        ) {
            LocalUsageActivity.makeCSV(
                snapshot: data,
                rangeTitle: range.scopeTitle,
                todayKey: todayKey
            )
        }
        if let feedback = outcome.successFeedback { exportStatus = feedback }
    }
}

/// 来源详情页复用的折叠近期明细区：仅挂载在具备 `.recentActivity` 能力的 5 个来源页
/// （Claude / Codex / Kimi Code / OpenCode / Gemini CLI），默认折叠不增加首屏噪音，
/// 且复用内存中已扫描的 `recentEvents`，不触发额外磁盘 IO。
struct SourceRecentActivityCard: View {
    let source: HistorySource
    var claude: ClaudeUsageResult? = nil
    var codex: CodexUsageResult? = nil
    var kimi: KimiUsageResult? = nil
    var openCode: OpenCodeUsageResult? = nil
    var gemini: GeminiUsageResult? = nil
    var antigravity: AntigravityUsageResult? = nil
    var range: UsageHistoryRange = .week
    @State private var isExpanded: Bool

    init(
        source: HistorySource,
        claude: ClaudeUsageResult? = nil,
        codex: CodexUsageResult? = nil,
        kimi: KimiUsageResult? = nil,
        openCode: OpenCodeUsageResult? = nil,
        gemini: GeminiUsageResult? = nil,
        antigravity: AntigravityUsageResult? = nil,
        range: UsageHistoryRange = .week,
        initialExpanded: Bool = false
    ) {
        self.source = source
        self.claude = claude
        self.codex = codex
        self.kimi = kimi
        self.openCode = openCode
        self.gemini = gemini
        self.antigravity = antigravity
        self.range = range
        _isExpanded = State(initialValue: initialExpanded)
    }

    var body: some View {
        Card {
            DisclosureGroup(
                source == .codex ? "近期事件增量（有界样本）" : "近期请求明细（有界样本）",
                isExpanded: $isExpanded
            ) {
                OverviewActivityCard(
                    enabledSources: [source],
                    claude: claude,
                    codex: codex,
                    kimi: kimi,
                    openCode: openCode,
                    gemini: gemini,
                    antigravity: antigravity,
                    range: range,
                    lockedSource: source,
                    embeddedInCard: true
                )
            }
            .font(Theme.cardTitleFont)
        }
    }
}
