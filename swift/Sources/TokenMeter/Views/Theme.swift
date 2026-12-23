import AppKit
import Charts
import SwiftUI

// 设计 token：macOS Tahoe Liquid Glass + 克制分层卡片系统，保留各工具品牌色。
enum Theme {
    static let brand = Color(hex: 0x4D6BFE)       // DeepSeek 品牌蓝
    static let flash = Color(hex: 0x4091FF)        // V4 Flash
    static let pro = Color(hex: 0xDA38F0)          // V4 Pro
    static let hit = Color(hex: 0x4091FF)          // 缓存命中
    static let miss = Color(hex: 0xFF9C2B)         // 缓存未命中
    static let input = Color(hex: 0x34C759)        // 新输入（未命中缓存的输入）
    static let response = Color(hex: 0x8B5CF6)     // 输出
    static let codex = Color(hex: 0x10A37F)        // OpenAI 绿
    static let claude = Color(hex: 0xD97757)       // Anthropic 橙
    static let kimi = Color(hex: 0x7C3AED)         // Kimi 紫
    static let cursor = Color(hex: 0x7C8AFF)       // Cursor 紫蓝
    static let opencode = Color(hex: 0xF59E0B)     // OpenCode 琥珀
    static let gemini = Color(hex: 0x4285F4)       // Gemini 蓝
    static let antigravity = Color(hex: 0x06B6D4)  // Antigravity 青
    static let copilot = Color(hex: 0x6E40C9)      // GitHub Copilot 紫
    static let qwen = Color(hex: 0x615CED)          // Qwen 蓝紫
    static let zhipu = Color(hex: 0x3859FF)         // 智谱品牌蓝

    static let panelWidth: CGFloat = 376
    static let panelHeight: CGFloat = 600
    static let corner: CGFloat = 12
    static let insetCorner: CGFloat = 8

    // 字号刻度（376pt 弹窗内的完整层级，新代码一律取这些档位，不再引入新的魔法数字）：
    //   26 hero 数字 · 14.5 页标题 · 12 卡片/连接标题 ·
    //   11 行标题(semibold)与正文细节(regular) · 10 脚注、徽章与 tertiary 说明。
    static let heroFont = Font.system(size: 26, weight: .bold, design: .rounded)
    static let pageTitleFont = Font.system(size: 14.5, weight: .semibold)
    static let sectionTitleFont = Font.system(size: 12.5, weight: .semibold)
    static let cardTitleFont = Font.system(size: 12, weight: .semibold)
    static let rowTitleFont = Font.system(size: 11, weight: .semibold)
    static let detailFont = Font.system(size: 11)
    static let footnoteFont = Font.system(size: 10)
    static let badgeFont = Font.system(size: 10, weight: .semibold)
    static let chartAxisFont = Font.system(size: 10)
    static let chartAxisForeground = Color.primary.opacity(0.55)
    static func chartAxisColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.58) : Color.black.opacity(0.55)
    }
    static func chartGridColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }
    static let minimumControlSize: CGFloat = 28

    // 纯中性分组画布底色，不掺杂色偏，让数据色与系统玻璃材质自然协调。
    static func canvasColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color(hex: 0x161618) : Color(hex: 0xF4F4F6)
    }

    static func cardFill(for colorScheme: ColorScheme, reduceTransparency: Bool) -> Color {
        if colorScheme == .dark {
            return Color.white.opacity(reduceTransparency ? 0.08 : 0.055)
        }
        return Color.white.opacity(reduceTransparency ? 1.0 : 0.80)
    }

    static func insetFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.032)
    }

    static func insetStroke(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.06)
    }
}

private struct IsOffscreenRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 离屏 PNG 渲染环境标记：真实弹窗由系统 NSPopover 提供通透玻璃底，
    /// 离屏无窗口背后内容时补上分组画布底色以保持层次一致。
    var isOffscreenRender: Bool {
        get { self[IsOffscreenRenderKey.self] }
        set { self[IsOffscreenRenderKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

// MARK: - Liquid Glass & Native Backdrop Primitives

/// AppKit 毛玻璃桥接：供 macOS 14–15 弹窗回退使用。
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
    }
}

/// 隐藏 macOS 外接鼠标模式下常驻的右侧传统黑色滚动槽，同时保留滚轮与触控板滚动。
struct ScrollIndicatorHider: NSViewRepresentable {
    func makeNSView(context: Context) -> HelperView { HelperView() }
    func updateNSView(_ nsView: HelperView, context: Context) { nsView.applyAndSchedule() }

    final class HelperView: NSView {
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyAndSchedule()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyAndSchedule()
        }

        override func layout() {
            super.layout()
            apply()
        }

        func applyAndSchedule() {
            apply()
            DispatchQueue.main.async { [weak self] in
                self?.apply()
            }
        }

        func apply() {
            guard let scrollView = enclosingScrollView else { return }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            if scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = false }
            if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
            if let scroller = scrollView.verticalScroller, !scroller.isHidden {
                scroller.isHidden = true
            }
            if let scroller = scrollView.horizontalScroller, !scroller.isHidden {
                scroller.isHidden = true
            }
        }
    }
}

/// 面板底层画布：macOS 26+ 在真实 NSPopover 中保持通透让系统 Liquid Glass 透出，
/// 顶部叠加一缕极轻的品牌环境光；macOS 14–15 回退到 HUD 毛玻璃；
/// 开启「降低透明度」或离屏渲染时回退到高对比分组画布色。
struct PopoverBackdropView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isOffscreenRender) private var isOffscreenRender

    var body: some View {
        if isOffscreenRender || reduceTransparency {
            Theme.canvasColor(for: colorScheme)
        } else if #available(macOS 26.0, *) {
            Color.clear
        } else {
            VisualEffectBackground(material: .hudWindow)
        }
    }
}

/// 顶部/工具栏控件组：macOS 26+ 使用 GlassEffectContainer 让相邻液态玻璃控件自然融合折射。
struct GlassToolbarGroup<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content
                }
            }
        } else {
            HStack(spacing: spacing) {
                content
            }
        }
    }
}

private struct GlassCapsuleChromeModifier: ViewModifier {
    var interactive: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isOffscreenRender) private var isOffscreenRender

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency, !isOffscreenRender {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
        } else {
            content
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.09),
                            lineWidth: 0.75
                        )
                )
        }
    }
}

private struct GlassCircleChromeModifier: ViewModifier {
    var hovering: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isOffscreenRender) private var isOffscreenRender

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency, !isOffscreenRender {
            content
                .background(
                    Circle().fill(Color.primary.opacity(hovering ? 0.06 : 0))
                )
                .glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(
                    Circle().fill(
                        hovering
                            ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.92))
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10),
                            lineWidth: 0.75
                        )
                )
                .shadow(
                    color: colorScheme == .dark ? Color.clear : Color.black.opacity(0.05),
                    radius: 2, y: 1
                )
        }
    }
}

/// 卡片/标题前的柔和染色圆角图标徽章。
struct SectionIconBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 24
    var iconSize: CGFloat = 12
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let radius = max(size * 0.29, 6)
        Image(systemName: icon)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(
                color.opacity(colorScheme == .dark ? 0.20 : 0.12),
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(color.opacity(colorScheme == .dark ? 0.28 : 0.16), lineWidth: 0.5)
            )
    }
}

/// 次级内嵌面板（用于明细汇总条、折叠说明区等）。
struct InsetSurface<Content: View>: View {
    var padding: CGFloat = 9
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.insetFill(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Theme.insetCorner, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.insetCorner, style: .continuous)
                    .strokeBorder(Theme.insetStroke(for: colorScheme), lineWidth: 0.5)
            )
    }
}

// MARK: - Chart Axes

// 所有 token 数量图表共用的 Y 轴：tokensShort 格式（30M / 1.2B），
// 替代 Swift Charts 默认的刻度文案。Charts 给出的刻度值是 Double，
// 必须走 Double 分支，否则自定义标签落空、回退到系统默认格式。
private struct TokenYAxisModifier: ViewModifier {
    let desiredCount: Int
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let labelColor = Theme.chartAxisColor(for: colorScheme)
        let gridColor = Theme.chartGridColor(for: colorScheme)
        content.chartYAxis {
            AxisMarks(values: .automatic(desiredCount: desiredCount)) { v in
                AxisGridLine().foregroundStyle(gridColor)
                AxisValueLabel {
                    if let n = v.as(Int.self) {
                        Text(Fmt.tokensShort(n))
                            .font(Theme.chartAxisFont)
                            .foregroundStyle(labelColor)
                    } else if let d = v.as(Double.self) {
                        Text(Fmt.tokenAxisLabel(d))
                            .font(Theme.chartAxisFont)
                            .foregroundStyle(labelColor)
                    }
                }
            }
        }
    }
}

private struct NumericYAxisModifier: ViewModifier {
    let desiredCount: Int
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let labelColor = Theme.chartAxisColor(for: colorScheme)
        let gridColor = Theme.chartGridColor(for: colorScheme)
        content.chartYAxis {
            AxisMarks(values: .automatic(desiredCount: desiredCount)) { value in
                AxisGridLine().foregroundStyle(gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(number, format: .number.precision(.significantDigits(1...15)))
                            .font(Theme.chartAxisFont)
                            .foregroundStyle(labelColor)
                    } else if let number = value.as(Int.self) {
                        Text(number, format: .number)
                            .font(Theme.chartAxisFont)
                            .foregroundStyle(labelColor)
                    }
                }
            }
        }
    }
}

private struct DateXAxisModifier: ViewModifier {
    let labels: [String: String]
    let desiredCount: Int
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let keys = ChartAxisTicks.sampledKeys(Array(labels.keys), maximumCount: desiredCount)
        let visibleKeys = Set(keys)
        let labelColor = Theme.chartAxisColor(for: colorScheme)
        content.chartXAxis {
            AxisMarks(values: keys) { value in
                AxisValueLabel {
                    if let key = value.as(String.self), visibleKeys.contains(key) {
                        Text(labels[key] ?? Fmt.mmdd(key))
                            .font(Theme.chartAxisFont)
                            .foregroundStyle(labelColor)
                    }
                }
            }
        }
    }
}

extension View {
    func glassCapsuleChrome(interactive: Bool = false) -> some View {
        modifier(GlassCapsuleChromeModifier(interactive: interactive))
    }

    func glassCircleChrome(hovering: Bool = false) -> some View {
        modifier(GlassCircleChromeModifier(hovering: hovering))
    }

    func tokenYAxis(desiredCount: Int = 5) -> some View {
        modifier(TokenYAxisModifier(desiredCount: desiredCount))
    }

    // Plain numerical axes keep their original units (count, USD, multiple).
    // Significant digits preserve small fractional amounts without forcing
    // currency rounding or abbreviating values as Token units.
    func numericYAxis(desiredCount: Int = 5) -> some View {
        modifier(NumericYAxisModifier(desiredCount: desiredCount))
    }

    // Data identity stays a complete date key; only its visible label is abbreviated.
    func dateXAxis(labels: [String: String] = [:], desiredCount: Int = 6) -> some View {
        modifier(DateXAxisModifier(labels: labels, desiredCount: desiredCount))
    }
}

enum ChartAxisTicks {
    static func sampledKeys(_ keys: [String], maximumCount: Int = 6) -> [String] {
        let keys = Array(Set(keys)).sorted()
        guard maximumCount > 0 else { return [] }
        guard keys.count > maximumCount else { return keys }
        guard maximumCount > 1 else { return [keys.last!] }
        return (0..<maximumCount).map { index in
            keys[Int((Double(index) * Double(keys.count - 1) / Double(maximumCount - 1)).rounded())]
        }
    }
}

// Flow layout for legends and captions: all labels remain visible in a narrow panel.
struct WrappingHStack: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arranged(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arranged(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                 proposal: ProposedViewSize(frame.size))
        }
    }

    private func arranged(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let width = max(proposal.width ?? .infinity, 1)
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let itemWidth = min(ideal.width, width)
            let size = view.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
            if x > 0, x + itemWidth > width {
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: itemWidth, height: size.height))
            usedWidth = max(usedWidth, x + itemWidth)
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
        // Keep the measured wrapping width for placement; returning only the
        // widest row could make placement wrap again into a taller layout.
        let measuredWidth = proposal.width.flatMap { $0.isFinite ? max($0, 1) : nil } ?? usedWidth
        return (CGSize(width: measuredWidth, height: y + rowHeight), frames)
    }
}

// MARK: - Unified Layered Cards & Progress

/// 统一分层卡片容器：遵循 Apple HIG——控制层用 Liquid Glass，内容层用纯净中性抬升卡片。
struct Card<Content: View>: View {
    var accentGlow: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.cardFill(for: colorScheme, reduceTransparency: reduceTransparency),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.09)
                        : Color.black.opacity(0.065),
                    lineWidth: 0.5
                )
            )
            .shadow(
                color: colorScheme == .dark ? Color.clear : Color.black.opacity(0.035),
                radius: 3,
                x: 0,
                y: 1
            )
            .disclosureGroupStyle(FullRowDisclosureStyle())
    }
}

/// 整行可点的折叠样式：替代 macOS 默认只能点左侧 13pt 小三角的原生 DisclosureGroup，
/// 支持整行悬停高亮、点击文字任意位置展开/收起与顺滑箭头旋转。
struct FullRowDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    configuration.isExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        configuration.isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(width: 12)
                    configuration.label
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .hoverHighlight()
            }
            .buttonStyle(.borderless)
            .focusEffectDisabled()
            .accessibilityValue(configuration.isExpanded ? "已展开" : "已收起")
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

/// 总览分区统一走分层卡片，告别扁平分割线流水账，与来源页/设置页共享同一套视觉语言。
struct OverviewSection<Content: View>: View {
    var accentGlow: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        Card(accentGlow: accentGlow) {
            content
        }
    }
}

/// 全 app 统一的粗胶囊进度条（6pt 胶囊，带刻度时 10pt）：借鉴 OpenUsage/Syrtis 的高可读性比例，
/// 柔和内凹轨道 + 立体渐变填充 + 清晰匀速参照刻度。
struct QuotaBar: View {
    let progress: Double   // 任意比例值，内部收敛到 0...1
    var tint: Color = Theme.brand
    // 可选参照刻度（0...1）：额度条上标"匀速消耗此刻应剩多少"，
    // 填充短于刻度即用得比匀速快
    var marker: Double? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fraction = min(max(progress, 0), 1)
        let barHeight: CGFloat = 5
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075))
                    .frame(height: barHeight)
                if fraction > 0 {
                    Capsule()
                        .fill(tint)
                        .frame(width: max(barHeight, fraction * geo.size.width), height: barHeight)
                }
                if let marker {
                    let x = min(max(marker, 0), 1) * geo.size.width
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.85 : 0.65))
                        .frame(width: 2, height: 9)
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.8),
                                    lineWidth: 0.5
                                )
                        )
                        .offset(x: min(max(x - 1, 0), max(geo.size.width - 2, 0)))
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: marker == nil ? barHeight : 9)
    }
}

// 菜单栏面板是纯鼠标场景：可点的行/卡需要悬停反馈，否则"能点"无从感知。
private struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                Color.primary.opacity(hovering ? (colorScheme == .dark ? 0.08 : 0.045) : 0),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight() -> some View { modifier(HoverHighlight()) }
}
