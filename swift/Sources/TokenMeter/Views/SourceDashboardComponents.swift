import SwiftUI
import Charts
import AppKit

/// 来源页快捷切换上下文：由 RootView 注入，让任意来源页顶栏标题可直接弹出菜单切到其他已启用来源，
/// 无需每次先返回总览再二次进入。
struct SourceSwitcherContext {
    let current: Provider
    let available: [Provider]
    let onSelect: (Provider) -> Void
}

private struct SourceSwitcherKey: EnvironmentKey {
    static let defaultValue: SourceSwitcherContext? = nil
}

extension EnvironmentValues {
    var sourceSwitcher: SourceSwitcherContext? {
        get { self[SourceSwitcherKey.self] }
        set { self[SourceSwitcherKey.self] = newValue }
    }
}

/// 统一的吸顶顶栏 + 滚动正文外壳：所有来源页与详情页共用，
/// 滚动浏览图表或长明细时，返回/刷新/设置圆形液态玻璃按钮始终停留在顶部触手可及。
struct SourceDashboardPage<Header: View, Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 9)
            Divider().opacity(0.14)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: spacing) {
                    content
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 14)
                .background(ScrollIndicatorHider())
            }
            .scrollIndicators(.hidden)
        }
    }
}

// 各来源页共用的轻量展示原语。只统一稳定的视觉结构，不试图把不同工具的
// Token、会话与配额语义塞进一个万能 Dashboard。
struct SourceDashboardHeader: View {
    @Environment(\.sourceSwitcher) private var sourceSwitcher
    let icon: String
    let title: String
    let color: Color
    var process: ProcessStatus.Snapshot?
    var showProcessCount = true
    var refreshing = false
    var onBack: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onSettings: (() -> Void)?
    // DashboardView 的地球入口；其他来源页不传
    var onOpenPlatform: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            if let onBack {
                SourceDashboardIconButton(
                    name: "chevron.left",
                    help: "返回上一页",
                    shortcutHint: "⌘[",
                    action: onBack
                )
                .keyboardShortcut("[", modifiers: .command)
            }
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 18)
            titleControl
            if let process {
                RunningBadge(snapshot: process, showCount: showProcessCount)
            }
            Spacer(minLength: 4)
            GlassToolbarGroup(spacing: 6) {
                if let onOpenPlatform {
                    SourceDashboardIconButton(
                        name: "globe", help: "打开 DeepSeek 开放平台", action: onOpenPlatform)
                }
                if let onRefresh {
                    SourceDashboardIconButton(
                        name: "arrow.clockwise", help: "刷新数据",
                        shortcutHint: "⌘R",
                        refreshing: refreshing, action: onRefresh)
                        .keyboardShortcut("r", modifiers: .command)
                }
                if let onSettings {
                    SourceDashboardIconButton(
                        name: "gearshape", help: "打开设置",
                        shortcutHint: "⌘,",
                        action: onSettings)
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
        }
    }

    @ViewBuilder
    private var titleControl: some View {
        if let switcher = sourceSwitcher, switcher.available.count > 1 {
            Menu {
                ForEach(switcher.available, id: \.self) { provider in
                    Button {
                        if provider != switcher.current {
                            switcher.onSelect(provider)
                        }
                    } label: {
                        HStack {
                            Text(provider.rawValue)
                            if provider == switcher.current {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(Theme.pageTitleFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .help("快速切换其他已启用来源")
            .accessibilityIdentifier("TokenMeter.SourceSwitcher")
        } else {
            Text(title)
                .font(Theme.pageTitleFont)
                .lineLimit(1)
        }
    }
}

// 图标按钮统一原语：28×28 热区、圆形 Liquid Glass 按钮（macOS 26+）与悬停加深。
// 全 app 的裸图标按钮都应走这里，不再各自手写 Button + .plain。
struct SourceDashboardIconButton: View {
    let name: String
    var help: String? = nil
    var shortcutHint: String? = nil
    var refreshing = false
    var prominentGlass = true
    let action: () -> Void
    @State private var hovering = false

    private var resolvedHelp: String? {
        guard let help else { return nil }
        guard let shortcutHint else { return help }
        return "\(help)（\(shortcutHint)）"
    }

    var body: some View {
        Button(action: action) {
            Group {
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(hovering ? Color.primary : Color.primary.opacity(0.68))
                }
            }
            .frame(width: Theme.minimumControlSize, height: Theme.minimumControlSize)
            .modifier(IconButtonChrome(prominentGlass: prominentGlass, hovering: hovering))
        }
        .buttonStyle(.borderless)
        .focusEffectDisabled()
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .modifier(OptionalHelp(text: resolvedHelp))
        .accessibilityLabel(help ?? "")
    }
}

private struct IconButtonChrome: ViewModifier {
    let prominentGlass: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        if prominentGlass {
            content.glassCircleChrome(hovering: hovering)
        } else {
            content.background(
                Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0))
            )
        }
    }
}

struct DashboardExportButton: View {
    let help: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        // 卡片内导出按钮保持轻量化，避免在内容层与玻璃导航栏争抢注意力（Apple HIG）
        SourceDashboardIconButton(
            name: "square.and.arrow.down",
            help: help,
            prominentGlass: false,
            action: action
        )
        .disabled(disabled)
    }
}

// .help() 不接受 String?，用 modifier 包一层条件
private struct OptionalHelp: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text {
            content.help(text)
        } else {
            content
        }
    }
}

// 各来源页统一的加载/空/错误占位：加载态带文案，错误与空态共用一套排版。
// 不再出现裸 spinner、无兜底 else、水平边距不一致的各写一套。
struct SourceReadFailureCard: View {
    let message: String
    let showingLastGood: Bool

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 5) {
                Label("读取失败", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .semibold))
                Text(message).font(.system(size: 11))
                Text(showingLastGood ? "显示上次成功数据，请检查目录权限后刷新。" : "本次用量尚不可确认，请检查目录权限后刷新。")
                    .font(.system(size: 11))
            }
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// 只共用读取状态，不合并各工具的指标、图表或统计口径。
struct SourceCollectionContent<Value, Content: View>: View {
    let cache: SourceCache<Value>
    let emptyMessage: String
    let content: (Value) -> Content

    init(cache: SourceCache<Value>, emptyMessage: String, @ViewBuilder content: @escaping (Value) -> Content) {
        self.cache = cache
        self.emptyMessage = emptyMessage
        self.content = content
    }

    var body: some View {
        let presentation = SourceCollectionPresentation(
            hasResult: cache.result != nil, loading: cache.loading, error: cache.error)
        if let error = presentation.error {
            SourceReadFailureCard(message: error, showingLastGood: presentation.showingLastGood)
        }
        if let value = cache.result {
            content(value)
        } else if presentation.content == .loading {
            SourceStateView(loading: true, message: "正在读取…")
        } else if presentation.error == nil {
            SourceStateView(message: emptyMessage)
        }
    }
}

struct SourceStateView: View {
    var loading = false
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            if loading {
                ProgressView().controlSize(.regular)
            } else {
                Image(systemName: "tray")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            Text(loading ? "正在读取…" : message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .padding(.horizontal, 20)
    }
}

// 今日分时柱图：24 小时单序列、空小时变暗，四个本地来源页共用，
// 保证高度、刻度与空柱处理一致（此前 70/76/125 三种高度、三种 X 轴写法）。
// 悬停可查值：说明行跟随指针下的钟点，未悬停显示最新有量的钟点。
struct SourceHourChart: View {
    struct Bar: Identifiable {
        let hour: Int
        let tokens: Int
        var id: Int { hour }
    }
    let bars: [Bar]
    let color: Color
    @State private var hoverHour: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if Self.isEmpty(bars) {
                // 零数据不画一排暗柱:统一空态占住图高,与总览小时图同文案
                ChartHover.emptyState(
                    message: "今日暂无小时用量",
                    hint: "产生用量后这里按小时累积",
                    minHeight: 114)
            } else {
                if let active = bars.first(where: { $0.hour == hoverHour })
                    ?? bars.last(where: { $0.tokens > 0 }) ?? bars.last {
                    ChartHoverCaption(label: "\(active.hour)时", total: active.tokens, parts: [])
                }
                Chart {
                    ForEach(bars) { bar in
                        BarMark(
                            x: .value("小时", bar.hour),
                            y: .value("Token", bar.tokens),
                            width: .fixed(7)
                        )
                        .foregroundStyle(color.opacity(bar.tokens > 0 ? 0.92 : 0.16))
                        .cornerRadius(2.5)
                    }
                    HoverHourRule(hour: hoverHour)
                }
                .chartXSelection(value: $hoverHour)
                .chartXScale(domain: 0...23)
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                        AxisValueLabel {
                            if let hour = value.as(Int.self) {
                                Text("\(hour)时")
                                    .font(Theme.chartAxisFont)
                                    .foregroundStyle(Theme.chartAxisForeground)
                            }
                        }
                    }
                }
                .tokenYAxis()
                .frame(height: 100)
            }
        }
    }

    /// 全天零用量(24 根柱全 0)
    static func isEmpty(_ bars: [Bar]) -> Bool {
        bars.allSatisfy { $0.tokens == 0 }
    }
}

// 今日分时卡：四个本地来源页（Claude / Codex / Kimi / Qwen）此前各自
// 手写同构的 Card + 标题 + SourceHourChart，此处收拢为共用组件并补上
// 导出按钮——逐小时一行（0-23 全钟点）与图同口径。Qwen 的「Session
// 结束时间归属」脚注经 note 参数带进，并随 CSV 口径行原样带出。
struct SourceHourCard: View {
    @Environment(\.usageNow) private var now
    let source: HistorySource
    let bars: [SourceHourChart.Bar]
    var observedDate: String? = nil
    let color: Color
    var note: String? = nil
    var previewExportStatus: String? = nil
    @State private var exportStatus: String?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("今日分时（Token）")
                        .font(Theme.cardTitleFont)
                    Spacer()
                    DashboardExportButton(
                        help: "导出今日分时 CSV（逐小时一行，附口径行）",
                        disabled: SourceHourChart.isEmpty(bars) || observedDate.map { $0 != DateUtil.key(now) } == true) {
                        exportCSV()
                    }
                }
                SourceHourChart(bars: bars, color: color)
                if let observedDate, observedDate != DateUtil.key(now) {
                    Text("今日分时尚未读取；上次扫描截至 \(Fmt.mmdd(observedDate))。")
                        .font(Theme.footnoteFont).foregroundStyle(.secondary)
                }
                if let note {
                    Text(note)
                        .font(Theme.footnoteFont).foregroundStyle(.secondary)
                }
                ExportFeedbackLine(status: exportStatus ?? previewExportStatus)
            }
        }
    }

    private func exportCSV() {
        guard observedDate.map({ $0 == DateUtil.key(now) }) ?? true else { return }
        let outcome = LocalTextExportPresenter.shared.export(
            title: "导出今日分时 CSV",
            filename: SourceHourCSVExport.suggestedFilename(source: source, todayKey: observedDate ?? DateUtil.key(now))
        ) {
            SourceHourCSVExport.makeCSV(
                source: source, bars: bars, note: note,
                todayKey: observedDate ?? DateUtil.key(now)
            )
        }
        if let feedback = outcome.successFeedback { exportStatus = feedback }
    }
}

struct SourceMetric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// 环比变化徽标：用量涨=花钱多标红、降=省钱标绿；无基期显示 —。
// Claude 周趋势卡与总览周环比卡共用同一语义。
struct ChangeBadge: View {
    let change: Double?

    var body: some View {
        Group {
            if let change {
                let isUp = change >= 0
                let tint: Color = isUp ? .red : .green
                Text("\(isUp ? "↑" : "↓") \(Fmt.percent(abs(change)))")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.12), in: Capsule())
            } else {
                Text("—")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

struct SourcePrivacyCard: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.shield")
            Text("仅读本机文件 · 绝不上报")
        }
        .font(Theme.footnoteFont)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 2)
        .help(text)
    }
}
