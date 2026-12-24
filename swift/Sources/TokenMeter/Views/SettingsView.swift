import SwiftUI

// 页面只拥有导航和各分区交互对象；分区隐藏后草稿、授权监听与导出反馈仍保留。
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    var onBack: () -> Void

    enum ExportPreset: Hashable {
        case all, d30, d90, custom
    }

    enum SettingsSection: String, CaseIterable, Identifiable {
        case dataSources = "数据来源"
        case accounts = "平台账户与额度"
        case subscriptions = "订阅与费用"
        case alerts = "菜单栏与提醒"
        case runtime = "刷新与启动"
        case tools = "工具与维护"
        var id: String { rawValue }

        var shortTitle: String {
            switch self {
            case .dataSources: return "来源"
            case .accounts: return "账户"
            case .subscriptions: return "订阅"
            case .alerts: return "提醒"
            case .runtime: return "刷新"
            case .tools: return "工具"
            }
        }
    }

    @State private var activeSection: SettingsSection?
    @StateObject private var sources = SettingsSourcesInteraction()
    @StateObject private var accounts = SettingsAccountsController()
    @StateObject private var subscriptions = SettingsSubscriptionsInteraction()
    @StateObject private var alerts: SettingsAlertsInteraction
    @StateObject private var runtime = SettingsRuntimeInteraction()
    @StateObject private var maintenance: SettingsMaintenanceInteraction

    init(
        onBack: @escaping () -> Void,
        initialExportPreset: ExportPreset = .all,
        initialSection: SettingsSection? = nil,
        initialSampleStatus: String = ""
    ) {
        self.onBack = onBack
        _activeSection = State(initialValue: initialSection)
        _alerts = StateObject(wrappedValue: SettingsAlertsInteraction(initialSampleStatus: initialSampleStatus))
        _maintenance = StateObject(wrappedValue: SettingsMaintenanceInteraction(initialExportPreset: initialExportPreset))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)
            sectionBar
                .padding(.horizontal, 14)
                .padding(.bottom, 9)
            Divider().opacity(0.14)
            ScrollViewReader { scroll in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        if shows(.dataSources) {
                            sectionTitle("数据来源")
                            SettingsSourcesSection(interaction: sources)
                        }
                        if shows(.accounts) {
                            sectionTitle("平台账户与额度")
                            SettingsAccountsSection(interaction: accounts)
                        }
                        if shows(.subscriptions) {
                            sectionTitle("订阅与费用")
                            SettingsSubscriptionsSection(interaction: subscriptions)
                        }
                        if shows(.alerts) {
                            sectionTitle("菜单栏与提醒")
                            SettingsAlertsSection(interaction: alerts)
                        }
                        if shows(.runtime) {
                            sectionTitle("刷新与启动")
                            SettingsRuntimeSection(interaction: runtime)
                        }
                        if shows(.tools) {
                            sectionTitle("工具与维护")
                            SettingsMaintenanceSection(interaction: maintenance)
                        }
                        footer
                    }
                    .controlSize(.small)
                    .padding(14)
                    .background(ScrollIndicatorHider())
                    .id("Settings.ContentTop")
                }
                .scrollIndicators(.hidden)
                .onChange(of: activeSection) { _, _ in
                    scroll.scrollTo("Settings.ContentTop", anchor: .top)
                }
            }
        }
        .onAppear {
            accounts.bind(to: state)
            runtime.prepare()
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(colorScheme == .light ? Color.primary.opacity(0.72) : Color.secondary)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    private func shows(_ section: SettingsSection) -> Bool {
        activeSection == nil || activeSection == section
    }

    // 单行 7 项等宽分段胶囊，与总览时间范围栏视觉同构，告别两行不对称标签墙。
    private var sectionBar: some View {
        HStack(spacing: 2) {
            sectionChip(nil, label: "全部", fullLabel: "全部")
            ForEach(SettingsSection.allCases) { section in
                sectionChip(section, label: section.shortTitle, fullLabel: section.rawValue)
            }
        }
        .padding(3)
        .glassCapsuleChrome()
    }

    private func sectionChip(_ section: SettingsSection?, label: String, fullLabel: String) -> some View {
        let selected = activeSection == section
        let isDark = colorScheme == .dark
        let fill: Color = isDark ? Color.white.opacity(0.16) : Color.white
        let stroke: Color = isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.06)
        let shadow: Color = isDark ? Color.clear : Color.black.opacity(0.06)
        return Button {
            activeSection = section
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.primary : (isDark ? Color.secondary : Color.primary.opacity(0.68)))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 22)
                .background {
                    if selected {
                        Capsule()
                            .fill(fill)
                            .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.5))
                            .shadow(color: shadow, radius: 2, y: 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .help("只看\(fullLabel)")
        .accessibilityLabel("只看\(fullLabel)")
        .accessibilityValue(selected ? "已选中" : "未选中")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("TokenMeter.Settings.Section.\(section?.id ?? "全部")")
    }

    private var header: some View {
        HStack(spacing: 8) {
            SourceDashboardIconButton(
                name: "chevron.left",
                help: "返回上一页",
                shortcutHint: "⌘[",
                action: onBack
            )
            .keyboardShortcut("[", modifiers: .command)
            Text("设置").font(Theme.pageTitleFont)
            Spacer()
        }
    }


    private var footer: some View {
        Text("TokenMeter v\(Updater.currentVersion) · 凭据只存本机 Keychain · 用量绝不上报")
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
    }


}
