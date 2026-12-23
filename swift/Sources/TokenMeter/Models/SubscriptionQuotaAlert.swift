import Foundation

// 订阅额度告警的纯函数层：从 Codex / Kimi / 智谱 / 火山方舟 / Antigravity 的配额结果里
// 取"最坏剩余百分比"，给出统一通知线（≤10%）、图标染色线（≤30% 橙、≤10% 红）、
// 跨平台最紧绷窗口摘要、动态状态栏仪表图标与菜单栏今日 API 等价展示文本。
enum SubscriptionQuotaAlert {
    struct TightestQuota: Equatable {
        let source: SubscriptionQuotaSource
        let groupTitle: String
        let groupSubtitle: String?
        let periodLabel: String
        let remainingPercent: Double
        let paceAhead: Bool
        let paceSummary: String?
        let resetAt: Date?

        /// 剩余 ≤25% 或当前消耗速度预计在重置前耗尽时，在总览首屏给出紧凑警示条。
        var needsAttention: Bool { remainingPercent <= 25 || paceAhead }
        var isCritical: Bool { remainingPercent <= 10 }

        var displayName: String {
            if let groupSubtitle, !groupSubtitle.isEmpty, groupSubtitle != groupTitle {
                return "\(groupTitle) · \(groupSubtitle)"
            }
            return groupTitle
        }
    }

    static func codexWorstRemainingPercent(_ result: CodexRateLimits, now: Date = Date()) -> Double? {
        worst(SubscriptionQuotaSnapshot(codex: result, now: now))
    }

    static func kimiWorstRemainingPercent(_ result: KimiQuotaResult, now: Date = Date()) -> Double? {
        worst(SubscriptionQuotaSnapshot(kimi: result, now: now))
    }

    static func zhipuWorstRemainingPercent(_ result: ZhipuQuotaResult, now: Date = Date()) -> Double? {
        worst(SubscriptionQuotaSnapshot(zhipu: result, now: now))
    }

    static func arkWorstRemainingPercent(_ result: ArkPlanQuotaSnapshot, now: Date = Date()) -> Double? {
        worst(SubscriptionQuotaSnapshot(ark: result, now: now))
    }

    static func antigravityWorstRemainingPercent(
        _ result: AntigravityQuotaSnapshot, now: Date = Date()
    ) -> Double? {
        worst(SubscriptionQuotaSnapshot(antigravity: result, now: now))
    }

    /// 跨全部已接入订阅源挑出当前未过期且剩余比例最低的窗口；同分时优先暴露节奏偏快的窗口。
    static func tightestWindow(
        in snapshot: SubscriptionQuotaSnapshot,
        now: Date = Date()
    ) -> TightestQuota? {
        let current = snapshot.evaluated(at: now)
        var best: TightestQuota?
        for group in current.groups {
            for period in group.periods {
                guard !period.isExpired,
                      let remaining = period.remainingPercent,
                      remaining.isFinite else { continue }
                let pace = period.pace
                let candidate = TightestQuota(
                    source: group.source,
                    groupTitle: group.title,
                    groupSubtitle: group.subtitle,
                    periodLabel: period.label,
                    remainingPercent: remaining,
                    paceAhead: pace?.isAhead ?? false,
                    paceSummary: pace.flatMap { $0.isAhead ? $0.summary(now: now) : nil },
                    resetAt: period.resetAt
                )
                guard let existing = best else {
                    best = candidate
                    continue
                }
                if candidate.remainingPercent < existing.remainingPercent {
                    best = candidate
                } else if candidate.remainingPercent == existing.remainingPercent,
                          candidate.paceAhead, !existing.paceAhead {
                    best = candidate
                }
            }
        }
        return best
    }

    /// 状态栏动态仪表盘 SF Symbol：根据跨平台最紧绷剩余百分比自动映射表针档位。
    static func statusGaugeSymbol(remainingPercent: Double?) -> String {
        guard let remaining = remainingPercent, remaining.isFinite else {
            return "gauge.with.dots.needle.50percent"
        }
        switch remaining {
        case ...15: return "gauge.with.dots.needle.0percent"
        case ...40: return "gauge.with.dots.needle.33percent"
        case ...65: return "gauge.with.dots.needle.50percent"
        case ...85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    /// 菜单栏「今日 API 等价」紧凑文案：严格区分缺价（—）、部分计价（≥$X.XX）与完整计价（$X.XX），
    /// 未知价格绝不显示为 $0.00。
    static func menubarCostText(summary: APIReferenceCostSummary) -> String {
        guard summary.totalTokens > 0, let amount = summary.pricedTotal, amount.isFinite else {
            return "—"
        }
        let prefix = summary.isFullyPriced ? "" : "≥"
        if amount >= 100 {
            return String(format: "%@$%.0f", prefix, amount)
        }
        return "\(prefix)\(Fmt.usd(amount))"
    }

    private static func worst(_ snapshot: SubscriptionQuotaSnapshot) -> Double? {
        snapshot.groups.flatMap(\.periods)
            .compactMap(\.remainingPercent)
            .min()
    }

    static func shouldNotify(remainingPercent: Double?) -> Bool {
        guard let remainingPercent, remainingPercent.isFinite else { return false }
        return remainingPercent <= 10
    }

    static func isWarn(_ remaining: Double) -> Bool {
        remaining <= 30
    }

    static func isCritical(_ remaining: Double) -> Bool {
        remaining <= 10
    }
}
