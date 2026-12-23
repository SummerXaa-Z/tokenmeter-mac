import SwiftUI
import Charts

// 图表悬停查值的共用原语：说明行 + 虚线参考线。
// 说明行放在图表上方，允许窄窗口换行：未悬停显示最新桶，选择时切换到对应桶。

/// 图表悬停说明行：桶标签 + 合计 + 主要分量（色点 + 数值）。
/// parts 传入未排序未过滤，内部按值取前几个非零分量。
struct ChartHoverCaption: View {
    let label: String
    let total: Int
    let parts: [(name: String, value: Int, color: Color)]
    // 该桶的 API 等价金额文本(如 "$12.34")；无金额数据的图表不传
    var amountText: String? = nil
    // 多系列图表的说明区预留第二行分量高度：悬停在零值日或单来源图例时
    // 不回缩高度，避免下方图表/图例跳动并触发悬停-重排振荡循环。
    var reservePartsLine: Bool = false

    var body: some View {
        let top = ChartHover.topParts(parts)
        return VStack(alignment: .leading, spacing: 4) {
            WrappingHStack {
                Text(label).font(Theme.rowTitleFont).foregroundStyle(.secondary)
                Text(Fmt.tokensShort(total)).font(Theme.rowTitleFont).monospacedDigit()
                if let amountText {
                    Text(amountText).font(Theme.detailFont).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if !top.visible.isEmpty {
                WrappingHStack {
                    ForEach(Array(top.visible.enumerated()), id: \.offset) { _, part in
                        HStack(spacing: 3) {
                            Circle().fill(part.color).frame(width: 4, height: 4)
                            Text("\(part.name) \(Fmt.tokensShort(part.value))")
                        }
                        .font(Theme.detailFont).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if top.overflowCount > 0 {
                        Text("+\(top.overflowCount) 项").font(Theme.detailFont).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: reservePartsLine ? 32 : 14, alignment: .topLeading)
    }
}

enum ChartHover {
    /// 桶内分量按值降序、剔除零值后只留前 limit 个；overflowCount 是其余非零分量数。
    static func topParts(
        _ parts: [(name: String, value: Int, color: Color)],
        limit: Int = 3
    ) -> (visible: [(name: String, value: Int, color: Color)], overflowCount: Int) {
        let nonzero = parts.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let visible = Array(nonzero.prefix(limit))
        return (visible, nonzero.count - visible.count)
    }

    /// 图表零数据时的统一占位：小图标 + 消息 + 可选引导行，占住图表高度、
    /// 居中呈现，切换有无数据版面不跳。message 保留各图的口径语义（如
    /// 「今日暂无小时用量」），hint 给一句引导（如「每次刷新后逐日累积」）。
    static func isEmpty(_ totals: [Int]) -> Bool {
        totals.allSatisfy { $0 == 0 }
    }

    @ViewBuilder
    static func emptyState(
        message: String, hint: String? = nil, minHeight: CGFloat = 120
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "chart.bar")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if let hint {
                Text(hint)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }

    /// 通用说明行装配：hover 指向的桶，缺省回落到最后一桶（buckets 按时间升序）。
    /// amountFor 把桶 label 映射为该桶的 API 等价金额文本，不传则不显示金额。
    @ViewBuilder
    static func caption(
        hover: String?,
        amountFor: ((String) -> String?)? = nil,
        buckets: [(label: String, total: Int, parts: [(name: String, value: Int, color: Color)])]
    ) -> some View {
        if let active = buckets.first(where: { $0.label == hover }) ?? buckets.last {
            ChartHoverCaption(
                label: active.label, total: active.total, parts: active.parts,
                amountText: amountFor?(active.label),
                reservePartsLine: buckets.contains { !$0.parts.isEmpty })
        }
    }
}

// Chart 内容里的悬停虚线参考线。x 值类型必须与该图表 BarMark 的 x 完全一致，
// 两种形态对应全库仅有的两类 x 轴：分类标签（日期）与数值（小时）。
private struct HoverRule<X: Plottable>: ChartContent {
    let name: String
    let x: X?

    var body: some ChartContent {
        if let x {
            RuleMark(x: .value(name, x))
                .foregroundStyle(Color.primary.opacity(0.25))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }
}

struct HoverDateRule: ChartContent {
    let date: String?
    var body: some ChartContent { HoverRule(name: "日期", x: date) }
}

struct HoverHourRule: ChartContent {
    let hour: Int?
    var body: some ChartContent { HoverRule(name: "小时", x: hour) }
}
