import SwiftUI

struct RootView: View {
    // 离屏验证显式固定时钟；真实 App 默认保持周期刷新。
    var fixedNow: Date? = nil
    @EnvironmentObject var state: AppState
    @StateObject private var historyReader = HistorySnapshotReader()
    @State private var navigation = DashboardNavigation()
    @State private var historyRange = UsageHistoryRange(
        rawValue: ConfigStore.shared.overviewHistoryRangeDays
    ) ?? .month
    private var view: AppView { navigation.current }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Coding 来源是否进入聚合只由用户开关决定；当前数据路径消失时仍保留
    // 已积累的历史。首页明细再按所选范围 Token > 0 过滤零用量来源。
    private var sources: [Provider] {
        SourceCatalog.entries.filter { state.isSourceEnabled($0.source) }.map(\.provider)
    }

    var body: some View {
        if let fixedNow {
            content.environment(\.usageNow, fixedNow)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { clock in
                content.environment(\.usageNow, clock.date)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Group {
                switch view {
                case .dashboard:
                    OverviewView(
                        range: historyRange,
                        sources: sources,
                        onSelectRange: { range in
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                historyRange = range
                            }
                            ConfigStore.shared.overviewHistoryRangeDays = range.rawValue
                        },
                        onOpenSource: { push(.source($0)) },
                        onOpenModel: { source, model in
                            push(.codingModel(source, model))
                        },
                        onOpenSkill: { entry, source, enabled in push(.skill(entry, source, enabled)) },
                        onSettings: { push(.settings) }
                    )
                    .transition(.opacity)
                case .source(let provider):
                    let back = { push(.dashboard) }
                    Group {
                        switch provider {
                        case .deepseek:
                            DashboardView(
                                onBack: back,
                                onSettings: { push(.settings) },
                                onDetail: { key in push(.detail(key)) })
                        case .claude:
                            ClaudeView(onBack: back, onSettings: { push(.settings) })
                        case .codex:
                            CodexView(onBack: back, onSettings: { push(.settings) })
                        case .kimi:
                            KimiView(onBack: back, onSettings: { push(.settings) })
                        case .opencode:
                            OpenCodeView(onBack: back, onSettings: { push(.settings) })
                        case .gemini:
                            GeminiView(onBack: back, onSettings: { push(.settings) })
                        case .antigravity:
                            AntigravityView(onBack: back, onSettings: { push(.settings) })
                        case .copilot:
                            CopilotView(onBack: back, onSettings: { push(.settings) })
                        case .qwen:
                            QwenCodeView(onBack: back, onSettings: { push(.settings) })
                        case .cursor:
                            CursorView(onBack: back, onSettings: { push(.settings) })
                        }
                    }
                    .environment(\.sourceSwitcher, SourceSwitcherContext(
                        current: provider,
                        available: sources,
                        onSelect: { push(.source($0)) }
                    ))
                    .transition(.opacity)
                case .settings:
                    SettingsView(
                        onBack: returnFromSettings
                    )
                    .transition(.opacity)
                case .detail(let key):
                    ModelDetailView(modelKey: key, onBack: { push(.source(.deepseek)) })
                        .transition(.opacity)
                case .codingModel(let source, let model):
                    CodingModelDetailView(
                        source: source, model: model,
                        onBack: { push(.dashboard) }, initialRange: historyRange)
                        .transition(.opacity)
                case .skill(let entry, let source, let enabled):
                    SkillDetailView(
                        entry: entry,
                        rangeTitle: historyRange.scopeTitle,
                        onBack: { push(.dashboard) },
                        sourceFilter: source,
                        enabledSources: enabled)
                        .transition(.opacity)
                }
            }
            .environment(\.sourceUsageRange, historyRange)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: Theme.panelWidth, height: Theme.panelHeight, alignment: .top)
        .background(PopoverBackdropView())
        .environmentObject(historyReader)
        .task(id: state.historyRevision) {
            historyReader.requireRevision(state.historyRevision)
            await state.flushHistoryWrites()
            // 同批来源完成时只发起一轮历史读取；取消视图等待不取消真实写入。
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard !Task.isCancelled else { return }
            await historyReader.refresh(revision: state.historyRevision, read: {
                try await state.readPersistedHistory()
            })
        }
        .onReceive(state.$historyRevision) { revision in
            historyReader.requireRevision(revision)
        }
        .onReceive(state.$historyWritesInFlight) { count in
            historyReader.writesPending = count > 0
        }
        .onChange(of: historyReader.completion) { _, completion in
            historyReader.reportCurrentCompletion(completion) {
                state.reportHistoryReadOutcome(succeeded: $0)
            }
        }
        // 详情对应来源被关闭时直接回首页；本地数据路径暂时消失不抹掉历史入口。
        .onChange(of: sources) { _, newSources in
            if case .source(let provider) = view, !newSources.contains(provider) {
                push(.dashboard)
            }
        }
        // 外部导航请求（如点击周报通知）：面板可能此刻才首次挂载（onAppear
        // 兜底消费）或已在别的页面（onChange 消费），两条路都走完即清空。
        .onAppear { consumePendingView() }
        .onChange(of: state.pendingView) { _, _ in consumePendingView() }
    }

    private func consumePendingView() {
        guard let pending = state.pendingView else { return }
        state.pendingView = nil
        push(pending)
    }

    // 页面切换统一走这里：带 0.18s 交叉淡入，替代此前的瞬切
    private func push(_ next: AppView) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            navigation.open(next)
        }
    }

    private func returnFromSettings() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            navigation.leaveSettings(enabledProviders: Set(sources))
        }
    }
}
