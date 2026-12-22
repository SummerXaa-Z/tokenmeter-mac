import Foundation

// 近期本地请求 / 用量事件明细（纯内存、有界窗口）。
//
// 与代理型工具（如 CC Switch proxy_request_logs）的边界区别：
// - TokenMeter 是只读本地扫描器，不是 HTTP 代理，因此不采集延迟、首字耗时、HTTP 状态码、
//   会话正文、路径或凭据，也不把会话日志等同于平台真实账单。
// - 仅对本地文件确有逐条时间戳与模型明细的 5 个来源生成明细：
//   Claude / Kimi / OpenCode / Gemini 为逐请求（assistant/usage.record），
//   Codex 为累计 token_count 事件增量（非严格 1:1 HTTP 请求）。
// - Copilot、Qwen Code、Cursor 与 DeepSeek 仅提供会话/账期/按日汇总，不编造逐请求记录。
// - 上游供应商字段仅在数据源显式记录时填充（目前仅 OpenCode SQLite 的 providerID），
//   其余工具不从模型名前缀猜测供应商。
// - 单条与汇总 API 等价严格区分「已知零价」与「缺价/缺汇率」：缺价为 .unpriced / nil，
//   绝不显示或导出为 $0.00。
// - 每来源内存上限为最近 200 条非零记录；该上限仅影响明细样本列表，不影响各采集器
//   基于全量扫描生成的 days / todayHours / dayModels 等完整聚合与小时图。若当前范围
//   存在被截断的更早记录，或范围超出 7 天实时扫描窗，Snapshot 显式暴露截断与范围限制，
//   禁止把样本小计呈现为完整期间总量。
struct LocalUsageActivityItem: Equatable, Identifiable {
    enum Granularity: String, Equatable {
        case request = "请求"
        case eventDelta = "事件增量"
    }

    let id: String
    let source: HistorySource
    let granularity: Granularity
    let timestamp: Date
    let usageDate: String              // YYYY-MM-DD（本地日，与按天计价同口径）
    let model: String
    let upstreamProvider: String?      // 仅当数据源显式记录上游供应商时非空（OpenCode providerID）
    let tally: ModelTokenTally
    // 仅当 OpenCode SQLite 显式存有非空 cost 数值时有值；NULL 保留 nil，不 coerced 成 0。
    let nativeEstimatedCostUSD: Double?

    var totalTokens: Int { tally.total }

    var cacheHitRate: Double? {
        let prompt = tally.promptTokens
        guard prompt > 0 else { return nil }
        return Double(tally.cached) / Double(prompt)
    }
}

enum LocalUsageActivity {
    // 每来源在内存中保留最近 200 条非零记录，避免重度 7 天/90 天扫描放大内存占用。
    static let perSourceLimit = 200

    struct BoundedBatch: Equatable {
        let items: [LocalUsageActivityItem]
        let totalCount: Int
    }

    struct TruncatedSource: Equatable {
        let source: HistorySource
        let retainedCount: Int
        let totalCount: Int
        let oldestRetainedDate: String?

        var omittedCount: Int { max(totalCount - retainedCount, 0) }
    }

    enum CostStatus: Equatable {
        case priced(usd: Double, isKnownZero: Bool)
        case unpriced
    }

    struct Filter: Equatable {
        var source: HistorySource? = nil
        var upstreamProvider: String? = nil
        var model: String? = nil

        var isActive: Bool {
            source != nil || upstreamProvider != nil || model != nil
        }
    }

    struct Snapshot: Equatable {
        let allItems: [LocalUsageActivityItem]
        let filter: Filter
        let items: [LocalUsageActivityItem]
        let availableSources: [HistorySource]
        let availableUpstreamProviders: [String]
        let availableModels: [String]
        let requestCount: Int
        let eventDeltaCount: Int
        let tally: ModelTokenTally
        let costSummary: APIReferenceCostSummary
        // 当前已启用、但数据源仅提供汇总（无逐请求明细）的 Coding 来源
        let aggregateOnlySources: [HistorySource]
        // 当前已启用且支持明细、但扫描出现读取错误（非权威）被跳过的来源
        let nonAuthoritativeSources: [HistorySource]
        // 当前时间范围内可能存在更早记录被每源 200 条上限截断的来源
        let truncatedSources: [TruncatedSource]
        // 所选范围超出本地 7 天实时扫描窗（30D / 全部）：明细只反映近 7 天实时样本
        let exceedsLiveScanWindow: Bool

        var totalTokens: Int { tally.total }

        /// 作用在当前筛选结果上的截断来源（单来源筛选时仅看该来源）。
        var activeTruncatedSources: [TruncatedSource] {
            guard let selected = filter.source else { return truncatedSources }
            return truncatedSources.filter { $0.source == selected }
        }

        var isTruncatedInCurrentScope: Bool { !activeTruncatedSources.isEmpty }
        var isPartialSample: Bool { isTruncatedInCurrentScope || exceedsLiveScanWindow }

        var cacheHitRate: Double? {
            let prompt = tally.promptTokens
            guard prompt > 0 else { return nil }
            return Double(tally.cached) / Double(prompt)
        }

        var countSummaryText: String {
            switch (requestCount > 0, eventDeltaCount > 0) {
            case (true, true):
                return "\(Fmt.int(requestCount)) 请求 · \(Fmt.int(eventDeltaCount)) 事件增量"
            case (true, false):
                return "\(Fmt.int(requestCount)) 条请求"
            case (false, true):
                return "\(Fmt.int(eventDeltaCount)) 条事件增量"
            case (false, false):
                return "0 条记录"
            }
        }

        /// 当小计与筛选仅覆盖截断样本或 7 天实时窗时给出明确口径提示；完整覆盖当前范围返回 nil。
        func sampleScopeNote(rangeTitle: String) -> String? {
            var parts: [String] = []
            if !activeTruncatedSources.isEmpty {
                let details = activeTruncatedSources.map {
                    "\($0.source.overviewName) 仅保留最近 \($0.retainedCount)/\($0.totalCount) 条"
                }.joined(separator: "、")
                parts.append("已达每源 \(LocalUsageActivity.perSourceLimit) 条上限（\(details)）")
            }
            if exceedsLiveScanWindow {
                parts.append("实时扫描仅覆盖近 7 天")
            }
            guard !parts.isEmpty else { return nil }
            return "\(parts.joined(separator: "；"))。以下小计与筛选仅代表已保留样本，非\(rangeTitle)完整总量。"
        }
    }

    /// 规范化并截断单来源原始记录，同时保留截断前的非零总条数供口径标注。
    static func boundedBatch(
        _ items: [LocalUsageActivityItem],
        limit: Int = perSourceLimit
    ) -> BoundedBatch {
        let nonEmpty = items.filter { !$0.tally.isEmpty }
        return BoundedBatch(
            items: bounded(nonEmpty, limit: limit),
            totalCount: nonEmpty.count
        )
    }

    /// 规范化并截断单来源原始记录：剔除零 Token、确定性倒序、生成不含路径/会话隐私的稳定 ID。
    static func bounded(
        _ items: [LocalUsageActivityItem],
        limit: Int = perSourceLimit
    ) -> [LocalUsageActivityItem] {
        guard limit > 0 else { return [] }
        let sorted = items
            .filter { !$0.tally.isEmpty }
            .sorted(by: itemOrder)
        return sorted.prefix(limit).enumerated().map { offset, item in
            let ms = Int64((item.timestamp.timeIntervalSince1970 * 1_000).rounded())
            return LocalUsageActivityItem(
                id: "\(item.source.rawValue)|\(ms)|\(offset)",
                source: item.source,
                granularity: item.granularity,
                timestamp: item.timestamp,
                usageDate: item.usageDate,
                model: item.model,
                upstreamProvider: item.upstreamProvider.flatMap(normalizedProvider),
                tally: item.tally,
                nativeEstimatedCostUSD: item.nativeEstimatedCostUSD
            )
        }
    }

    static func build(
        enabledSources: [HistorySource],
        claude: ClaudeUsageResult? = nil,
        codex: CodexUsageResult? = nil,
        kimi: KimiUsageResult? = nil,
        openCode: OpenCodeUsageResult? = nil,
        gemini: GeminiUsageResult? = nil,
        antigravity: AntigravityUsageResult? = nil,
        filter rawFilter: Filter = .init(),
        range: UsageHistoryRange = .week,
        todayKey: String = DateUtil.today(),
        estimator: APICostEstimator = APIReferencePricingCatalog.estimator,
        conversionRates: [String: Double] = APIReferencePricingCatalog.conversionRatesToUSD
    ) -> Snapshot {
        let codingSources = SourceCatalog.codingAgentSources.filter(Set(enabledSources).contains)
        let startKey = rangeStartKey(range, todayKey: todayKey)
        var nonAuthoritative: [HistorySource] = []
        var truncated: [TruncatedSource] = []
        var merged: [LocalUsageActivityItem] = []

        func ingest(
            _ source: HistorySource,
            events: [LocalUsageActivityItem],
            reportedTotal: Int
        ) {
            merged.append(contentsOf: events)
            let validRetained = events
                .filter { !$0.tally.isEmpty && ModelUsageHistoryStore.isDateKey($0.usageDate) && $0.usageDate <= todayKey }
                .sorted(by: itemOrder)
            let totalCount = max(reportedTotal, validRetained.count)
            guard totalCount > validRetained.count else { return }
            // bounded 按时间降序保留最新记录，被截断的更早记录时间均 <= oldestRetained。
            // 若 range 有起点且 oldestRetainedDate < startKey（如 1D 下第 200 条已在昨日），
            // 说明当日记录未被截断；否则被截断的更早记录可能落入当前范围，必须显式标注。
            let oldestDate = validRetained.last?.usageDate
            let affectsScope: Bool
            if let startKey, let oldestDate {
                affectsScope = oldestDate >= startKey
            } else {
                affectsScope = true
            }
            if affectsScope {
                truncated.append(TruncatedSource(
                    source: source,
                    retainedCount: validRetained.count,
                    totalCount: totalCount,
                    oldestRetainedDate: oldestDate
                ))
            }
        }

        for source in codingSources {
            switch source {
            case .claude:
                if let claude {
                    if claude.isAuthoritative {
                        ingest(.claude, events: claude.recentEvents, reportedTotal: claude.recentEventsTotalCount)
                    } else {
                        nonAuthoritative.append(.claude)
                    }
                }
            case .codex:
                if let codex {
                    if codex.isAuthoritative {
                        ingest(.codex, events: codex.recentEvents, reportedTotal: codex.recentEventsTotalCount)
                    } else {
                        nonAuthoritative.append(.codex)
                    }
                }
            case .kimi:
                if let kimi {
                    ingest(.kimi, events: kimi.recentEvents, reportedTotal: kimi.recentEventsTotalCount)
                }
            case .opencode:
                if let openCode {
                    ingest(.opencode, events: openCode.recentEvents, reportedTotal: openCode.recentEventsTotalCount)
                }
            case .gemini:
                if let gemini {
                    ingest(.gemini, events: gemini.recentEvents, reportedTotal: gemini.recentEventsTotalCount)
                }
            case .antigravity:
                if let antigravity {
                    ingest(.antigravity, events: antigravity.recentEvents, reportedTotal: antigravity.recentEventsTotalCount)
                }
            case .copilot, .qwen, .cursor, .deepseek:
                break
            }
        }

        let scoped = merged
            .filter { item in
                guard !item.tally.isEmpty,
                      ModelUsageHistoryStore.isDateKey(item.usageDate),
                      item.usageDate <= todayKey else { return false }
                if let startKey { return item.usageDate >= startKey }
                return true
            }
            .sorted(by: itemOrder)

        let sourceSet = Set(scoped.map(\.source))
        let availableSources = codingSources.filter(sourceSet.contains)

        var filter = rawFilter
        if let selectedSource = filter.source, !availableSources.contains(selectedSource) {
            filter.source = nil
        }

        let bySource = filter.source.map { selected in
            scoped.filter { $0.source == selected }
        } ?? scoped

        let availableProviders = Set(bySource.compactMap(\.upstreamProvider))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        if let selectedProvider = filter.upstreamProvider,
           !availableProviders.contains(selectedProvider) {
            filter.upstreamProvider = nil
        }

        let byProvider = filter.upstreamProvider.map { selected in
            bySource.filter { $0.upstreamProvider == selected }
        } ?? bySource

        let availableModels = Set(byProvider.map(\.model))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        if let selectedModel = filter.model, !availableModels.contains(selectedModel) {
            filter.model = nil
        }

        let matched = filter.model.map { selected in
            byProvider.filter { $0.model == selected }
        } ?? byProvider

        var tally = ModelTokenTally()
        var requestCount = 0
        var eventDeltaCount = 0
        var costSamples: [APICostSample] = []
        costSamples.reserveCapacity(matched.count)

        for item in matched {
            tally += item.tally
            switch item.granularity {
            case .request: requestCount += 1
            case .eventDelta: eventDeltaCount += 1
            }
            let pricingDate = max(item.usageDate, APIReferencePricingCatalog.firstObservedAt)
            costSamples.append(APICostSample(
                model: item.model,
                tokens: item.tally.breakdown,
                usageDate: pricingDate,
                source: item.source
            ))
        }

        let costSummary = APIReferenceCostSummary(
            samples: costSamples,
            estimator: estimator,
            referenceDate: APIReferencePricingCatalog.observedAt,
            conversionRates: conversionRates
        )

        let aggregateOnly = codingSources.filter {
            !SourceCatalog.descriptor(for: $0).capabilities.contains(.recentActivity)
        }

        return Snapshot(
            allItems: scoped,
            filter: filter,
            items: matched,
            availableSources: availableSources,
            availableUpstreamProviders: availableProviders,
            availableModels: availableModels,
            requestCount: requestCount,
            eventDeltaCount: eventDeltaCount,
            tally: tally,
            costSummary: costSummary,
            aggregateOnlySources: aggregateOnly,
            nonAuthoritativeSources: nonAuthoritative,
            truncatedSources: truncated,
            exceedsLiveScanWindow: range == .month || range == .all
        )
    }

    static func referenceCost(
        for item: LocalUsageActivityItem,
        estimator: APICostEstimator = APIReferencePricingCatalog.estimator,
        conversionRates: [String: Double] = APIReferencePricingCatalog.conversionRatesToUSD
    ) -> CostStatus {
        guard !item.tally.isEmpty else { return .priced(usd: 0, isKnownZero: true) }
        let pricingDate = max(item.usageDate, APIReferencePricingCatalog.firstObservedAt)
        guard let estimate = estimator.estimate(
            model: item.model,
            usageDate: pricingDate,
            tokens: item.tally.breakdown
        ) else {
            return .unpriced
        }
        let usd: Double
        if estimate.currency == "USD" {
            usd = estimate.total
        } else if let rate = conversionRates[estimate.currency], rate > 0 {
            usd = estimate.total * rate
        } else {
            return .unpriced
        }
        return .priced(usd: usd, isKnownZero: usd == 0)
    }

    static func costDisplayText(_ status: CostStatus) -> String {
        switch status {
        case .unpriced:
            return "缺价"
        case .priced(let usd, let isKnownZero):
            if isKnownZero { return "$0.00（已知零价）" }
            if usd > 0, usd < 0.005 { return "<$0.01" }
            return Fmt.usd(usd)
        }
    }

    static func compactCostText(_ status: CostStatus) -> String {
        switch status {
        case .unpriced:
            return "缺价"
        case .priced(let usd, let isKnownZero):
            if isKnownZero { return "$0.00" }
            if usd > 0, usd < 0.005 { return "<$0.01" }
            return Fmt.usd(usd)
        }
    }

    static func summaryCostText(_ cost: APIReferenceCostSummary) -> String {
        guard cost.totalTokens > 0 else { return "—" }
        guard let amount = cost.pricedTotal else { return "缺价" }
        let formatted = (amount > 0 && amount < 0.005) ? "<$0.01" : Fmt.usd(amount)
        return (cost.isFullyPriced ? "" : "至少 ") + formatted
    }

    static func nativeEstimatedCostText(_ usd: Double) -> String {
        if usd > 0, usd < 0.005 { return "<$0.01" }
        return Fmt.usd(usd)
    }

    static func makeCSV(
        snapshot: Snapshot,
        rangeTitle: String,
        todayKey: String = DateUtil.today(),
        timeZone: TimeZone = .current,
        estimator: APICostEstimator = APIReferencePricingCatalog.estimator,
        conversionRates: [String: Double] = APIReferencePricingCatalog.conversionRatesToUSD
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [[String]] = [[
            "时间", "来源", "记录类型", "上游供应商", "模型",
            "新输入", "缓存读取", "缓存写入", "输出", "推理", "合计Token", "API等价参考(USD)",
        ]]

        for item in snapshot.items {
            let costCell: String
            switch referenceCost(for: item, estimator: estimator, conversionRates: conversionRates) {
            case .unpriced:
                costCell = ""
            case .priced(let usd, _):
                costCell = String(format: "%.6f", usd)
            }
            lines.append([
                formatter.string(from: item.timestamp),
                ModelRankingCSVExport.escaped(item.source.overviewName),
                item.granularity.rawValue,
                ModelRankingCSVExport.escaped(item.upstreamProvider ?? ""),
                ModelRankingCSVExport.escaped(item.model),
                String(item.tally.input),
                String(item.tally.cached),
                String(item.tally.cacheWrite),
                String(item.tally.output),
                String(item.tally.reasoning),
                String(item.tally.total),
                costCell,
            ])
        }

        var filterNotes: [String] = []
        if let source = snapshot.filter.source { filterNotes.append("来源=\(source.overviewName)") }
        if let provider = snapshot.filter.upstreamProvider { filterNotes.append("供应商=\(provider)") }
        if let model = snapshot.filter.model { filterNotes.append("模型=\(model)") }

        var notes: [String] = [
            "口径",
            "范围 \(rangeTitle)（实时本地扫描窗内每源最多保留最近 \(perSourceLimit) 条）",
            filterNotes.isEmpty ? "筛选 全部" : "筛选 " + filterNotes.joined(separator: " · "),
            "本地会话日志统计，非平台账单或代理请求日志（不含延迟与 HTTP 状态码）",
            "上游供应商仅在来源显式记录时填写（目前仅 OpenCode），留空表示未记录",
            "API 等价按用量当日生效公开价估算，缺价留空（不代表零成本）",
        ]
        if let scopeNote = snapshot.sampleScopeNote(rangeTitle: rangeTitle) {
            notes.append("覆盖说明：\(scopeNote)")
        }
        if !snapshot.aggregateOnlySources.isEmpty {
            let names = snapshot.aggregateOnlySources.map(\.overviewName).joined(separator: "、")
            notes.append("无逐请求明细来源（仅提供汇总）：\(names)")
        }
        notes.append("导出于 \(todayKey)")
        for note in notes {
            lines.append([ModelRankingCSVExport.escaped(note)])
        }

        return lines.map { $0.joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    static func suggestedFilename(
        filter: Filter,
        todayKey: String = DateUtil.today()
    ) -> String {
        var parts = ["TokenMeter-activity"]
        if let source = filter.source {
            let token = ModelRankingCSVExport.sanitizedNameToken(source.overviewName)
            if !token.isEmpty { parts.append(token) }
        }
        if let provider = filter.upstreamProvider {
            let token = ModelRankingCSVExport.sanitizedNameToken(provider)
            if !token.isEmpty { parts.append(token) }
        }
        parts.append(todayKey)
        return parts.joined(separator: "-") + ".csv"
    }

    private static func normalizedProvider(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return trimmed
    }

    private static func rangeStartKey(_ range: UsageHistoryRange, todayKey: String) -> String? {
        guard let dayCount = range.fixedDayCount,
              let today = DateUtil.date(from: todayKey) else { return nil }
        return DateUtil.key(DateUtil.addDays(today, 1 - dayCount))
    }

    private static func itemOrder(_ lhs: LocalUsageActivityItem, _ rhs: LocalUsageActivityItem) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
        if lhs.source.rawValue != rhs.source.rawValue { return lhs.source.rawValue < rhs.source.rawValue }
        if lhs.model != rhs.model { return lhs.model < rhs.model }
        let lp = lhs.upstreamProvider ?? "", rp = rhs.upstreamProvider ?? ""
        if lp != rp { return lp < rp }
        if lhs.tally.total != rhs.tally.total { return lhs.tally.total > rhs.tally.total }
        if lhs.tally.output != rhs.tally.output { return lhs.tally.output > rhs.tally.output }
        if lhs.tally.input != rhs.tally.input { return lhs.tally.input > rhs.tally.input }
        if lhs.tally.cached != rhs.tally.cached { return lhs.tally.cached > rhs.tally.cached }
        if lhs.tally.cacheWrite != rhs.tally.cacheWrite { return lhs.tally.cacheWrite > rhs.tally.cacheWrite }
        return lhs.tally.reasoning > rhs.tally.reasoning
    }
}
