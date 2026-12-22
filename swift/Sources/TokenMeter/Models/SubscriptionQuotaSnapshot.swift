import Foundation

enum SubscriptionQuotaSource: String, Equatable {
    case codex
    case kimiCode
    case ark
    case zhipu
    case antigravity
}

struct SubscriptionQuotaPeriod: Equatable, Identifiable {
    let id: String
    let label: String
    let remainingPercent: Double?
    let resetAt: Date?
    let detail: String?
    // 窗口起点：由窗口时长从重置时间回推，供额度节奏预测；时长未知时为 nil
    var windowStart: Date? = nil
    var evaluatedAt: Date = Date()

    var isExpired: Bool { QuotaWindowFreshness.isExpired(resetAt: resetAt, now: evaluatedAt) }

    func evaluated(at now: Date) -> SubscriptionQuotaPeriod {
        .init(id: id, label: label,
              remainingPercent: QuotaWindowFreshness.remainingPercent(remainingPercent, resetAt: resetAt, now: now),
              resetAt: resetAt, detail: detail, windowStart: windowStart, evaluatedAt: now)
    }

    var pace: QuotaPace? {
        QuotaPace.compute(remainingPercent: remainingPercent, windowStart: windowStart,
                          resetAt: resetAt, now: evaluatedAt)
    }
}

struct SubscriptionQuotaExtraUsage: Equatable {
    let balanceCents: Int
    let totalCents: Int
    let monthlyChargeLimitEnabled: Bool
    let monthlyChargeLimitCents: Int
    let monthlyUsedCents: Int
    let currency: String
}

struct SubscriptionQuotaGroup: Equatable, Identifiable {
    let id: String
    let source: SubscriptionQuotaSource
    let title: String
    let subtitle: String?
    let periods: [SubscriptionQuotaPeriod]
    let extraUsage: SubscriptionQuotaExtraUsage?
    var observedAt: Date? = nil

    func evaluated(at now: Date) -> SubscriptionQuotaGroup {
        .init(id: id, source: source, title: title, subtitle: subtitle,
              periods: periods.map { $0.evaluated(at: now) }, extraUsage: extraUsage, observedAt: observedAt)
    }
}

// 将各订阅源不同的配额结构归一为 UI 可直接平铺的 group / period。
// 加载失败、未登录等状态仍由 AppState/UI 各自维护，不混入纯数据模型。
struct SubscriptionQuotaSnapshot: Equatable {
    let groups: [SubscriptionQuotaGroup]
    let evaluatedAt: Date

    init(
        codex: CodexRateLimits? = nil,
        kimi: KimiQuotaResult? = nil,
        ark: ArkPlanQuotaSnapshot? = nil,
        zhipu: ZhipuQuotaResult? = nil,
        antigravity: AntigravityQuotaSnapshot? = nil,
        kimiObservedAt: Date? = nil,
        zhipuObservedAt: Date? = nil,
        now: Date = Date()
    ) {
        var result: [SubscriptionQuotaGroup] = []
        if let codexGroup = Self.codexGroup(codex) { result.append(codexGroup) }
        if let kimi {
            var group = Self.kimiGroup(kimi)
            group.observedAt = kimiObservedAt
            result.append(group)
        }
        result.append(contentsOf: Self.arkGroups(ark))
        if let zhipu {
            var group = Self.zhipuGroup(zhipu)
            group.observedAt = zhipuObservedAt
            result.append(group)
        }
        result.append(contentsOf: Self.antigravityGroups(antigravity))
        groups = result.map { $0.evaluated(at: now) }
        evaluatedAt = now
    }

    private init(groups: [SubscriptionQuotaGroup], evaluatedAt: Date) {
        self.groups = groups
        self.evaluatedAt = evaluatedAt
    }

    func evaluated(at now: Date) -> SubscriptionQuotaSnapshot {
        .init(groups: groups.map { $0.evaluated(at: now) }, evaluatedAt: now)
    }

    private static func codexGroup(_ limits: CodexRateLimits?) -> SubscriptionQuotaGroup? {
        // additional_rate_limits 是灰度/实验通道；订阅总览只接主 codex 通道。
        guard let limits, limits.isMain else { return nil }
        var periods: [SubscriptionQuotaPeriod] = []
        if let primary = limits.primary {
            periods.append(SubscriptionQuotaPeriod(
                id: "codex:subscription:primary",
                label: label(windowMinutes: primary.windowMinutes),
                remainingPercent: primary.resetsAt.timeIntervalSince1970 > 0
                    ? remaining(fromUsedPercent: primary.usedPercent) : nil,
                resetAt: validResetDate(primary.resetsAt),
                detail: nil,
                windowStart: QuotaPace.windowStart(
                    resetAt: validResetDate(primary.resetsAt),
                    seconds: TimeInterval(primary.windowMinutes) * 60)
            ))
        }
        if let secondary = limits.secondary {
            periods.append(SubscriptionQuotaPeriod(
                id: "codex:subscription:secondary",
                label: label(windowMinutes: secondary.windowMinutes),
                remainingPercent: secondary.resetsAt.timeIntervalSince1970 > 0
                    ? remaining(fromUsedPercent: secondary.usedPercent) : nil,
                resetAt: validResetDate(secondary.resetsAt),
                detail: nil,
                windowStart: QuotaPace.windowStart(
                    resetAt: validResetDate(secondary.resetsAt),
                    seconds: TimeInterval(secondary.windowMinutes) * 60)
            ))
        }
        return SubscriptionQuotaGroup(
            id: "codex:subscription",
            source: .codex,
            title: "Codex",
            subtitle: normalizedText(limits.planType?.uppercased()),
            periods: periods,
            extraUsage: nil,
            observedAt: limits.asOf
        )
    }

    private static func kimiGroup(_ result: KimiQuotaResult) -> SubscriptionQuotaGroup {
        var periods: [SubscriptionQuotaPeriod] = []
        // 与 Kimi 官方/CC Switch 的阅读顺序一致：短窗口（通常 5 小时）在前，
        // 顶层 usage 对应的周额度在后。若后端把同一行同时放进两处，只展示一次。
        let visibleLimits = result.limits.filter { row in
            guard let summary = result.summary else { return true }
            return !sameKimiQuota(row, summary)
        }
        let sortedLimits = visibleLimits.enumerated().sorted { lhs, rhs in
            let left = kimiSortKey(lhs.element)
            let right = kimiSortKey(rhs.element)
            if left != right { return left < right }
            if lhs.element.name != rhs.element.name {
                return (lhs.element.name ?? "") < (rhs.element.name ?? "")
            }
            return lhs.offset < rhs.offset
        }
        var occurrences: [String: Int] = [:]
        for (_, row) in sortedLimits {
            let key = kimiPeriodKey(row)
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            periods.append(kimiPeriod(
                row,
                id: "kimi-code:subscription:limit:\(key):\(occurrence)",
                fallbackLabel: row.name ?? "额度"
            ))
        }
        if let summary = result.summary {
            periods.append(kimiPeriod(
                summary,
                id: "kimi-code:subscription:summary",
                fallbackLabel: "周额度"
            ))
        }

        let extra = result.extraUsage.map {
            SubscriptionQuotaExtraUsage(
                balanceCents: $0.balanceCents,
                totalCents: $0.totalCents,
                monthlyChargeLimitEnabled: $0.monthlyChargeLimitEnabled,
                monthlyChargeLimitCents: $0.monthlyChargeLimitCents,
                monthlyUsedCents: $0.monthlyUsedCents,
                currency: $0.currency
            )
        }
        return SubscriptionQuotaGroup(
            id: "kimi-code:subscription",
            source: .kimiCode,
            title: "Kimi Code",
            subtitle: result.origin == .officialAPI ? "KIMI API" : "LOCAL",
            periods: periods,
            extraUsage: extra
        )
    }

    private static func kimiPeriod(
        _ row: KimiQuotaRow,
        id: String,
        fallbackLabel: String
    ) -> SubscriptionQuotaPeriod {
        let resetAt = parseISO8601(row.resetAt)
        return SubscriptionQuotaPeriod(
            id: id,
            label: row.window.map(label(kimiWindow:)) ?? fallbackLabel,
            remainingPercent: clampPercent(row.remainingPercent),
            resetAt: resetAt,
            // Kimi 没有公开这组整数的稳定业务单位；只展示百分比与重置时间，
            // 避免被误解成 Token 数或请求数。
            detail: nil,
            windowStart: QuotaPace.windowStart(
                resetAt: resetAt,
                seconds: row.window.map { TimeInterval(kimiSortKeyMinutes($0)) * 60 })
        )
    }

    private static func arkGroups(_ snapshot: ArkPlanQuotaSnapshot?) -> [SubscriptionQuotaGroup] {
        guard let snapshot else { return [] }
        return snapshot.items
            .filter(\.subscribed)
            .sorted(by: arkItemOrder)
            .map { item in
                var occurrences: [String: Int] = [:]
                let periods = item.periods.sorted(by: arkPeriodOrder).map { period in
                    let occurrence = occurrences[period.label, default: 0]
                    occurrences[period.label] = occurrence + 1
                    let resetAt = parseISO8601(period.resetAt)
                    return SubscriptionQuotaPeriod(
                        id: "ark:\(item.product):\(period.label):\(occurrence)",
                        label: label(arkPeriod: period.label),
                        remainingPercent: clampPercent(period.remainingPercent),
                        resetAt: resetAt,
                        detail: arkDetail(period, product: item.product),
                        windowStart: arkWindowStart(period.label, resetAt: resetAt)
                    )
                }
                return SubscriptionQuotaGroup(
                    id: "ark:\(item.product)",
                    source: .ark,
                    title: arkTitle(item.product),
                    subtitle: normalizedText(item.tier?.uppercased()),
                    periods: periods,
                    extraUsage: nil,
                    observedAt: snapshot.fetchedAt
                )
            }
    }

    // session 窗口时长不固定，不回推起点
    private static func arkWindowStart(_ label: String, resetAt: Date?) -> Date? {
        switch label.lowercased() {
        case "5h": return QuotaPace.windowStart(resetAt: resetAt, seconds: 5 * 3600)
        case "weekly": return QuotaPace.windowStart(resetAt: resetAt, seconds: 7 * 86_400)
        case "monthly": return QuotaPace.monthWindowStart(resetAt: resetAt)
        default: return nil
        }
    }

    private static func arkDetail(_ period: ArkPlanQuotaPeriod, product: String) -> String? {
        guard let used = period.used, let total = period.total else { return nil }
        let base = "已用 \(quantity(used)) / \(quantity(total))"
        return product.hasPrefix("agent-plan") ? "\(base) AFP" : base
    }

    private static func zhipuGroup(_ result: ZhipuQuotaResult) -> SubscriptionQuotaGroup {
        var periods: [SubscriptionQuotaPeriod] = []
        if let fiveHour = result.fiveHour {
            periods.append(zhipuPeriod(
                fiveHour,
                id: "zhipu:subscription:five-hour",
                label: "5小时",
                tokenDetail: true,
                windowStart: QuotaPace.windowStart(resetAt: fiveHour.resetAt, seconds: 5 * 3600)
            ))
        }
        if let weekly = result.weekly {
            periods.append(zhipuPeriod(
                weekly,
                id: "zhipu:subscription:weekly",
                label: "每周",
                tokenDetail: true,
                windowStart: QuotaPace.windowStart(resetAt: weekly.resetAt, seconds: 7 * 86_400)
            ))
        }
        if let toolCalls = result.toolCalls {
            periods.append(zhipuPeriod(
                toolCalls,
                id: "zhipu:subscription:tool-calls",
                label: "工具调用",
                tokenDetail: false,
                windowStart: QuotaPace.monthWindowStart(resetAt: toolCalls.resetAt)
            ))
        }
        return SubscriptionQuotaGroup(
            id: "zhipu:subscription",
            source: .zhipu,
            title: "智谱 GLM",
            subtitle: normalizedText(result.level?.uppercased()),
            periods: periods,
            extraUsage: nil
        )
    }

    // 智谱的 percentage 是已用百分比；token 窗附绝对量（10.3M / 40M），
    // 工具调用窗是次数（72 / 1000 次），与方舟的 detail 口径一致。
    private static func zhipuPeriod(
        _ tier: ZhipuQuotaTier,
        id: String,
        label: String,
        tokenDetail: Bool,
        windowStart: Date?
    ) -> SubscriptionQuotaPeriod {
        var detail: String?
        if let used = tier.used, let total = tier.total {
            if tokenDetail, let usedTokens = intTokenCount(used),
               let totalTokens = intTokenCount(total) {
                detail = "已用 \(Fmt.tokensShort(usedTokens)) / \(Fmt.tokensShort(totalTokens))"
            } else {
                detail = "已用 \(quantity(used)) / \(quantity(total)) 次"
            }
        }
        return SubscriptionQuotaPeriod(
            id: id,
            label: label,
            remainingPercent: remaining(fromUsedPercent: tier.usedPercent),
            resetAt: tier.resetAt,
            detail: detail,
            windowStart: windowStart
        )
    }

    private static func intTokenCount(_ value: Double) -> Int? {
        guard value.isFinite,
              value >= Double(Int.min), value <= Double(Int.max)
        else { return nil }
        return Int(value.rounded())
    }

    private static func antigravityGroups(
        _ snapshot: AntigravityQuotaSnapshot?
    ) -> [SubscriptionQuotaGroup] {
        guard let snapshot else { return [] }
        guard !snapshot.groups.isEmpty else {
            return [SubscriptionQuotaGroup(
                id: "antigravity:summary",
                source: .antigravity,
                title: "Antigravity",
                subtitle: "SHARED / PAYG",
                periods: [],
                extraUsage: nil,
                observedAt: snapshot.fetchedAt
            )]
        }
        return snapshot.groups.enumerated().map { groupIndex, group in
            var occurrences: [String: Int] = [:]
            let sortedBuckets = group.buckets.sorted(by: antigravityBucketOrder)
            let periods = sortedBuckets.map { bucket -> SubscriptionQuotaPeriod in
                let windowKey = (bucket.window ?? bucket.id).lowercased()
                let occurrence = occurrences[windowKey, default: 0]
                occurrences[windowKey] = occurrence + 1
                let resetAt = parseISO8601(bucket.resetTime)
                return SubscriptionQuotaPeriod(
                    id: "antigravity:\(normalizedIDPart(group.name)):\(normalizedIDPart(bucket.id)):\(occurrence)",
                    label: label(antigravityBucket: bucket),
                    remainingPercent: clampPercent(bucket.remainingPercent),
                    resetAt: resetAt,
                    detail: nil,
                    windowStart: antigravityWindowStart(bucket.window, resetAt: resetAt)
                )
            }
            return SubscriptionQuotaGroup(
                id: "antigravity:\(normalizedIDPart(group.name)):\(groupIndex)",
                source: .antigravity,
                title: "Antigravity",
                subtitle: normalizedText(group.name),
                periods: periods,
                extraUsage: nil,
                observedAt: snapshot.fetchedAt
            )
        }
    }

    private static func antigravityWindowStart(_ window: String?, resetAt: Date?) -> Date? {
        guard let window = window?.lowercased() else { return nil }
        switch window {
        case "5h": return QuotaPace.windowStart(resetAt: resetAt, seconds: 5 * 3600)
        case "weekly", "7d", "1w": return QuotaPace.windowStart(resetAt: resetAt, seconds: 7 * 86_400)
        case "monthly", "30d": return QuotaPace.monthWindowStart(resetAt: resetAt)
        default: return nil
        }
    }

    private static func label(antigravityBucket bucket: AntigravityQuotaBucket) -> String {
        switch bucket.window?.lowercased() {
        case "5h": return "5小时"
        case "weekly", "7d", "1w": return "周"
        case "monthly", "30d": return "月"
        case "daily", "1d", "24h": return "日"
        default:
            return normalizedText(bucket.window) ?? normalizedText(bucket.name) ?? "额度"
        }
    }

    private static func antigravityBucketOrder(
        _ lhs: AntigravityQuotaBucket, _ rhs: AntigravityQuotaBucket
    ) -> Bool {
        let left = antigravityWindowRank(lhs.window)
        let right = antigravityWindowRank(rhs.window)
        return left == right ? lhs.id < rhs.id : left < right
    }

    private static func antigravityWindowRank(_ window: String?) -> Int {
        switch window?.lowercased() {
        case "5h": return 0
        case "daily", "1d", "24h": return 1
        case "weekly", "7d", "1w": return 2
        case "monthly", "30d": return 3
        default: return 100
        }
    }

    private static func arkTitle(_ product: String) -> String {
        switch product {
        case "agent-plan": return "火山方舟 Agent Plan"
        case "coding-plan": return "火山方舟 Coding Plan"
        case "agent-plan-team": return "火山方舟 Agent Plan 团队版"
        case "coding-plan-team": return "火山方舟 Coding Plan 团队版"
        default: return "火山方舟 \(product)"
        }
    }

    private static func label(arkPeriod: String) -> String {
        switch arkPeriod.lowercased() {
        case "5h": return "5小时"
        case "weekly": return "周"
        case "monthly": return "月"
        case "session": return "会话"
        default: return arkPeriod
        }
    }

    private static func label(windowMinutes: Int) -> String {
        switch windowMinutes {
        case 300: return "5小时"
        case 10_080: return "周"
        case 43_200: return "月"
        default:
            if windowMinutes > 0, windowMinutes % 1_440 == 0 {
                return "\(windowMinutes / 1_440)天"
            }
            if windowMinutes > 0, windowMinutes % 60 == 0 {
                return "\(windowMinutes / 60)小时"
            }
            return "\(windowMinutes)分钟"
        }
    }

    private static func label(kimiWindow: KimiQuotaWindow) -> String {
        switch (kimiWindow.duration, kimiWindow.unit) {
        case (5, .hour): return "5小时"
        case (1, .week): return "周"
        case (1, .day): return "日"
        case (let value, .minute): return "\(value)分钟"
        case (let value, .hour): return "\(value)小时"
        case (let value, .day): return "\(value)天"
        case (let value, .week): return "\(value)周"
        }
    }

    private static func remaining(fromUsedPercent usedPercent: Double) -> Double? {
        clampPercent(100 - usedPercent)
    }

    private static func clampPercent(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 100)
    }

    private static func validResetDate(_ value: Date) -> Date? {
        value.timeIntervalSince1970 > 0 ? value : nil
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return ISO8601DateFormatter.subscriptionFractional.date(from: value)
            ?? ISO8601DateFormatter.subscriptionStandard.date(from: value)
    }

    private static func arkItemOrder(_ lhs: ArkPlanQuotaItem, _ rhs: ArkPlanQuotaItem) -> Bool {
        let left = arkProductRank(lhs.product)
        let right = arkProductRank(rhs.product)
        return left == right ? lhs.product < rhs.product : left < right
    }

    private static func arkProductRank(_ product: String) -> Int {
        switch product {
        case "agent-plan": return 0
        case "coding-plan": return 1
        case "agent-plan-team": return 2
        case "coding-plan-team": return 3
        default: return 100
        }
    }

    private static func arkPeriodOrder(_ lhs: ArkPlanQuotaPeriod, _ rhs: ArkPlanQuotaPeriod) -> Bool {
        let left = arkPeriodRank(lhs.label)
        let right = arkPeriodRank(rhs.label)
        return left == right ? lhs.label < rhs.label : left < right
    }

    private static func arkPeriodRank(_ label: String) -> Int {
        switch label.lowercased() {
        case "5h", "session": return 0
        case "weekly": return 1
        case "monthly": return 2
        default: return 100
        }
    }

    private static func kimiSortKey(_ row: KimiQuotaRow) -> Int {
        guard let window = row.window else { return Int.max }
        return kimiSortKeyMinutes(window)
    }

    private static func kimiSortKeyMinutes(_ window: KimiQuotaWindow) -> Int {
        let minutes: Int
        switch window.unit {
        case .minute: minutes = window.duration
        case .hour: minutes = safeMultiply(window.duration, 60)
        case .day: minutes = safeMultiply(window.duration, 1_440)
        case .week: minutes = safeMultiply(window.duration, 10_080)
        }
        return max(minutes, 0)
    }

    private static func safeMultiply(_ lhs: Int, _ rhs: Int) -> Int {
        let value = lhs.multipliedReportingOverflow(by: rhs)
        return value.overflow ? Int.max : value.partialValue
    }

    private static func sameKimiQuota(_ lhs: KimiQuotaRow, _ rhs: KimiQuotaRow) -> Bool {
        lhs.window == rhs.window
            && lhs.used == rhs.used
            && lhs.limit == rhs.limit
            && lhs.resetAt == rhs.resetAt
    }

    private static func kimiPeriodKey(_ row: KimiQuotaRow) -> String {
        guard let window = row.window else {
            return normalizedIDPart(row.name ?? "unknown")
        }
        return kimiWindowKey(window)
    }

    private static func kimiWindowKey(_ window: KimiQuotaWindow) -> String {
        "\(window.unit.rawValue)-\(window.duration)"
    }

    private static func normalizedIDPart(_ value: String) -> String {
        let scalars = value.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : "-"
        }
        let normalized = String(scalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return normalized.isEmpty ? "unknown" : normalized
    }

    private static func normalizedText(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
        else { return nil }
        return value
    }

    private static func quantity(_ value: Double) -> String {
        if value.rounded() == value,
           value >= Double(Int64.min), value <= Double(Int64.max) {
            return String(Int64(value))
        }
        return String(format: "%.2f", value)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}

private extension ISO8601DateFormatter {
    static let subscriptionStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static let subscriptionFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
