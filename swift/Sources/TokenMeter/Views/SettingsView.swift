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
            Divider().opacity(0.32)
            ScrollViewReader { scroll in
                ScrollView {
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
                    .padding(14)
                    .id("Settings.ContentTop")
                }
                .scrollIndicators(.automatic)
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
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    private func shows(_ section: SettingsSection) -> Bool {
        activeSection == nil || activeSection == section
    }

    // 全部与六区始终可见，不依赖横向滚动发现入口；内容仍可全部直读。
    private var sectionBar: some View {
        VStack(spacing: 5) {
            GlassToolbarGroup(spacing: 5) {
                sectionChip(nil, label: "全部")
                ForEach([SettingsSection.dataSources, .accounts]) { section in
                    sectionChip(section, label: section.rawValue)
                }
            }
            GlassToolbarGroup(spacing: 5) {
                ForEach([SettingsSection.subscriptions, .alerts, .runtime, .tools]) { section in
                    sectionChip(section, label: section.rawValue)
                }
            }
        }
    }

    private func sectionChip(_ section: SettingsSection?, label: String) -> some View {
        let selected = activeSection == section
        return Button {
            activeSection = section
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(
                    selected
                        ? (colorScheme == .dark ? Color.white : Theme.brand)
                        : Color.secondary
                )
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background {
                    if selected {
                        Capsule()
                            .fill(
                                colorScheme == .dark
                                    ? Theme.brand.opacity(0.36)
                                    : Color.white
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    colorScheme == .dark
                                        ? Theme.brand.opacity(0.55)
                                        : Theme.brand.opacity(0.28),
                                    lineWidth: 0.75
                                )
                            )
                            .shadow(
                                color: colorScheme == .dark
                                    ? Color.clear : Color.black.opacity(0.06),
                                radius: 2, y: 1
                            )
                    } else {
                        Capsule()
                            .fill(Theme.insetFill(for: colorScheme))
                            .overlay(
                                Capsule().strokeBorder(
                                    Theme.insetStroke(for: colorScheme),
                                    lineWidth: 0.5
                                )
                            )
                    }
                }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("只看\(label)")
        .accessibilityValue(selected ? "已选中" : "未选中")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("TokenMeter.Settings.Section.\(section?.id ?? "全部")")
    }

    private var header: some View {
        HStack(spacing: 10) {
            SourceDashboardIconButton(
                name: "chevron.left",
                help: "返回上一页",
                shortcutHint: "⌘[",
                action: onBack
            )
            .keyboardShortcut("[", modifiers: .command)
            SectionIconBadge(icon: "gearshape.fill", color: Theme.brand, size: 26, iconSize: 13)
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
