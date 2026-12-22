import Foundation
import Combine
import SwiftUI

extension Notification.Name {
    // 数据或监控设置改变后通知 AppDelegate 立刻刷新，不等 15 分钟定时周期。
    static let statusRefreshRequested = Notification.Name("statusRefreshRequested")
}

// 全局状态，对应原版 App 组件的 state + effect + 自动刷新定时器。
@MainActor
final class AppState: ObservableObject {
    typealias RefreshSource = HistorySource

    enum RefreshTrigger {
        case scheduled
        case panelOpen

        var forceLocalReload: Bool {
            switch self {
            case .scheduled: return true
            case .panelOpen: return false
            }
        }
    }

    @Published var balance: Balance?
    @Published var balanceState: LoadState = .loading
    @Published var usage: UsageResult?
    @Published var usageState: LoadState = .loading
    @Published private(set) var historyRevision: UInt = 0
    @Published private(set) var historyWritesInFlight = 0
    @Published private(set) var historyPersistenceError: String?
    private var historyWriteFailures: Set<HistoryPersistenceCoordinator.Destination> = []
    private var historyReadFailed = false
    // 最近一次采集记录(CollectAttemptLog)的版本号:loadX 每轮采集后 +1,
    // 健康面板监听它以及时刷新「最近一次采集」行。
    @Published private(set) var collectRevision: UInt = 0

    @Published var refreshIntervalSeconds: Int = 60
    @Published var autoRefreshEnabled: Bool = false
    @Published var deepseekEnabled: Bool = true
    @Published var claudeEnabled: Bool = true
    @Published var codexEnabled: Bool = true
    @Published var codexLiveQuotaEnabled: Bool = false
    @Published var kimiEnabled: Bool = true
    @Published var opencodeEnabled: Bool = true
    @Published var geminiEnabled: Bool = true
    @Published var antigravityEnabled: Bool = true
    @Published var copilotEnabled: Bool = true
    @Published var qwenEnabled: Bool = true
    @Published var cursorEnabled: Bool = true
    @Published var claudeDailyLimitM: Int = 0
    @Published var menubarInfoMode: String = "claude"
    // 外部触发的一次性导航请求（如点击周报通知回到总览）：RootView 挂载
    // （onAppear）或已在面板上（onChange）时消费并清空；重复请求同一页
    // 也会再次触发（两次赋值之间必然经过 nil）。
    @Published var pendingView: AppView?

    // 本地源缓存：数据提到 AppState 跨 popover/tab 持久，切 tab 或重开面板
    // 不再重扫；只有手动刷新、定时器、或缓存超过 TTL 才真正重新加载。
    @Published var claude: SourceCache<ClaudeUsageResult> = .init()
    @Published var codex: SourceCache<CodexUsageResult> = .init()
    @Published private(set) var codexLiveRateLimits: [CodexRateLimits] = []
    private(set) var codexLiveQuotaRevision: UInt = 0
    private var codexLiveQuotaLoadedAt: Date?
    private var codexLiveQuotaSucceededAt: Date?
    private var codexLiveQuotaExpiryTask: Task<Void, Never>?

    var codexAllRateLimits: [CodexRateLimits] {
        codexLiveQuotaEnabled && !codexLiveRateLimits.isEmpty
            ? codexLiveRateLimits : (codex.result?.allRateLimits ?? [])
    }
    var codexRateLimits: CodexRateLimits? { codexAllRateLimits.first }
    @Published var kimi: SourceCache<KimiUsageResult> = .init()
    @Published var opencode: SourceCache<OpenCodeUsageResult> = .init()
    @Published var gemini: SourceCache<GeminiUsageResult> = .init()
    @Published var antigravity: SourceCache<AntigravityUsageResult> = .init()
    @Published var copilot: SourceCache<CopilotUsageResult> = .init()
    @Published var qwen: SourceCache<QwenCodeUsageResult> = .init()
    @Published var cursor: SourceCache<CursorUsageResult> = .init()

    // 订阅剩余量是当前快照，不是 Token 历史。Kimi 优先使用用户明确
    // 配置在 Keychain 的 Key 查询官方接口，未配置时只读本机 loopback；
    // 方舟只通过已登录 arkcli 读取。快照都不落盘。
    @Published var kimiQuota: QuotaCache<KimiQuotaResult> = .init()
    @Published var arkPlanQuota: QuotaCache<ArkPlanQuotaSnapshot> = .init()
    // 智谱订阅额度同样只在用户明确配置 Key 后查询官方接口。
    @Published var zhipuQuota: QuotaCache<ZhipuQuotaResult> = .init()
    // Antigravity 订阅额度通过本机已登录官方 agy CLI (`agy usage --json`) 读取。
    @Published var antigravityQuota: QuotaCache<AntigravityQuotaSnapshot> = .init()

    // 缓存新鲜度：60s 内视为新鲜，View 出现时直接复用
    static let sourceTTL: TimeInterval = 60
    nonisolated static let kimiQuotaLastGoodTTL: TimeInterval = 10 * 60
    nonisolated static let zhipuQuotaLastGoodTTL: TimeInterval = 10 * 60
    nonisolated static let arkPlanQuotaLastGoodTTL: TimeInterval = 10 * 60
    nonisolated static let antigravityQuotaLastGoodTTL: TimeInterval = 10 * 60
    nonisolated static let codexLiveQuotaLastGoodTTL: TimeInterval = 10 * 60

    private let store = ConfigStore.shared
    private let historyPersistence: HistoryPersistenceCoordinator
    private let historyWrites = HistoryWriteScheduler()
    // 每次来源开关改变都换代；关闭后重新开启也不能接纳旧一轮扫描结果。
    private var localCollectionVersions = LocalCollectionVersions()
    private let scheduledRefreshBatch = ScheduledRefreshBatchGate()
    private var timer: Timer?
    private var balanceRefresh = ForcedRefreshCoalescer()
    private var usageRefresh = ForcedRefreshCoalescer()
    private var claudeRefresh = ForcedRefreshCoalescer()
    private var codexRefresh = ForcedRefreshCoalescer()
    private var kimiRefresh = ForcedRefreshCoalescer()
    private var opencodeRefresh = ForcedRefreshCoalescer()
    private var geminiRefresh = ForcedRefreshCoalescer()
    private var antigravityRefresh = ForcedRefreshCoalescer()
    private var copilotRefresh = ForcedRefreshCoalescer()
    private var qwenRefresh = ForcedRefreshCoalescer()
    private var cursorRefresh = ForcedRefreshCoalescer()
    private(set) var cursorCollectionRevision: UInt = 0
    private var kimiQuotaRefresh = ForcedRefreshCoalescer()
    private var kimiQuotaExpiryTask: Task<Void, Never>?
    private var zhipuQuotaRefresh = ForcedRefreshCoalescer()
    private var zhipuQuotaExpiryTask: Task<Void, Never>?
    private lazy var accountQuotaConnections = AccountQuotaConnections(
        store: store,
        onKimiChanged: { [weak self] in self?.replaceKimiQuota($0) },
        onZhipuChanged: { [weak self] in self?.replaceZhipuQuota($0) })
    private var arkPlanQuotaRefresh = ForcedRefreshCoalescer()
    private var antigravityQuotaRefresh = ForcedRefreshCoalescer()
    private let balanceRefreshCompletion = RefreshCompletionWaiter()
    private let usageRefreshCompletion = RefreshCompletionWaiter()
    private let claudeRefreshCompletion = RefreshCompletionWaiter()
    private let codexRefreshCompletion = RefreshCompletionWaiter()
    private let kimiRefreshCompletion = RefreshCompletionWaiter()
    private let opencodeRefreshCompletion = RefreshCompletionWaiter()
    private let geminiRefreshCompletion = RefreshCompletionWaiter()
    private let antigravityRefreshCompletion = RefreshCompletionWaiter()
    private let copilotRefreshCompletion = RefreshCompletionWaiter()
    private let qwenRefreshCompletion = RefreshCompletionWaiter()
    private let cursorRefreshCompletion = RefreshCompletionWaiter()
    private let kimiQuotaRefreshCompletion = RefreshCompletionWaiter()
    private let zhipuQuotaRefreshCompletion = RefreshCompletionWaiter()
    private let arkPlanQuotaRefreshCompletion = RefreshCompletionWaiter()
    private let antigravityQuotaRefreshCompletion = RefreshCompletionWaiter()

    init(historyPersistence: HistoryPersistenceCoordinator = .live) {
        self.historyPersistence = historyPersistence
        refreshIntervalSeconds = store.refreshIntervalSeconds
        autoRefreshEnabled = store.autoRefreshEnabled
        deepseekEnabled = store.deepseekMonitorEnabled
        claudeEnabled = store.claudeMonitorEnabled
        codexEnabled = store.codexMonitorEnabled
        codexLiveQuotaEnabled = store.codexLiveQuotaEnabled
        kimiEnabled = store.kimiMonitorEnabled
        opencodeEnabled = store.opencodeMonitorEnabled
        geminiEnabled = store.geminiMonitorEnabled
        antigravityEnabled = store.antigravityMonitorEnabled
        copilotEnabled = store.copilotMonitorEnabled
        qwenEnabled = store.qwenMonitorEnabled
        cursorEnabled = store.cursorMonitorEnabled
        claudeDailyLimitM = store.claudeDailyTokenLimitM
        menubarInfoMode = store.menubarInfoMode
    }

    // 余额加载，对应 loadBalance
    func loadBalance(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard balanceRefresh.request(force: force) else {
            await balanceRefreshCompletion.wait()
            return
        }
        defer {
            NotificationCenter.default.post(name: .statusRefreshRequested, object: nil)
            balanceRefreshCompletion.resumeAll()
        }

        while true {
            balanceState = .loading
            let credential = store.apiKeyRead
            let key = credential.value
            if let error = credential.error {
                balanceState = .error(error.errorDescription ?? "账户凭据暂不可用")
            } else if let key, !key.isEmpty {
                do {
                    let loaded = try await DeepSeekAPI.fetchBalance(apiKey: key)
                    if balanceRefresh.acceptsResult(inputIsCurrent: store.credApiKey == key) {
                        balance = loaded
                        balanceState = .ok
                    }
                } catch let err as APIError {
                    if balanceRefresh.acceptsResult(inputIsCurrent: store.credApiKey == key) {
                        if case .noKey = err { balanceState = .noKey }
                        else { balanceState = .error(err.errorDescription ?? "查询失败") }
                    }
                } catch {
                    if balanceRefresh.acceptsResult(inputIsCurrent: store.credApiKey == key) {
                        balanceState = .error(error.localizedDescription)
                    }
                }
            } else {
                balance = nil
                balanceState = .noKey
            }

            guard balanceRefresh.finish() else { break }
        }
    }

    // 用量加载（含跨月拼接），对应 fetchCurrentUsage + loadUsage
    func loadUsage(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard usageRefresh.request(force: force) else {
            await usageRefreshCompletion.wait()
            return
        }
        defer { usageRefreshCompletion.resumeAll() }

        while true {
            usageState = .loading
            let credential = store.usageTokenRead
            let token = credential.value
            if let error = credential.error {
                usageState = .error(error.errorDescription ?? "账户凭据暂不可用")
            } else if let token, !token.isEmpty {
                do {
                    let loaded = try await fetchCurrentUsage(token: token)
                    if usageRefresh.acceptsResult(inputIsCurrent: store.credUsageToken == token) {
                        usage = loaded
                        usageState = .ok
                        persistDailyHistory(.deepseek, days: loaded.days.map {
                            (date: $0.date, totalTokens: $0.totalTokens, cost: $0.totalCost)
                        }, authoritative: false)
                    }
                } catch let err as APIError {
                    // 失败保留上次成功快照（last-good，与余额/本地来源一致），
                    // 只切换状态；凭据移除（下方无 Token 分支）才清空数据。
                    if usageRefresh.acceptsResult(inputIsCurrent: store.credUsageToken == token) {
                        if case .noToken = err { usageState = .noKey }
                        else { usageState = .error(err.errorDescription ?? "查询失败") }
                    }
                } catch {
                    if usageRefresh.acceptsResult(inputIsCurrent: store.credUsageToken == token) {
                        usageState = .error(error.localizedDescription)
                    }
                }
            } else {
                usage = nil
                usageState = .noKey
            }

            await flushHistoryWrites()
            guard usageRefresh.finish() else { break }
        }
    }

    // 当近 7 天跨月时，把上月数据拼到前面，对应 fetchCurrentUsage
    private func fetchCurrentUsage(token: String) async throws -> UsageResult {
        let now = Date()
        let cal = Calendar.current
        let comp = cal.dateComponents([.year, .month], from: now)
        let current = try await DeepSeekAPI.fetchUsage(
            token: token, month: comp.month ?? 1, year: comp.year ?? 2026)

        let sixAgoMonth = cal.dateComponents([.month], from: DateUtil.addDays(now, -6)).month
        guard sixAgoMonth != comp.month else { return current }

        do {
            let prev = DateUtil.previousMonth(now)
            let prevUsage = try await DeepSeekAPI.fetchUsage(
                token: token, month: prev.month, year: prev.year)
            let days = try DeepSeekAPI.checkedUsageDays(prevUsage.days + current.days)
            return UsageResult(models: current.models,
                               days: days,
                               monthCost: current.monthCost)
        } catch {
            return current
        }
    }

    func refreshAll(force: Bool = false) {
        Task { await refresh(scope: .platform, force: force) }
    }

    // 自动刷新覆盖所有已启用监控源。
    // 定时批次未完成时后续 tick 不排补跑；面板仍可复用/等待当前请求。
    func refreshEnabledSources(trigger: RefreshTrigger = .scheduled) {
        let scope: RefreshScope = switch trigger {
        case .scheduled: .scheduled
        case .panelOpen: .overview
        }
        Task { await refresh(scope: scope, force: trigger.forceLocalReload) }
    }

    func isSourceEnabled(_ source: HistorySource) -> Bool {
        switch source {
        case .deepseek: return deepseekEnabled
        case .claude: return claudeEnabled
        case .codex: return codexEnabled
        case .kimi: return kimiEnabled
        case .opencode: return opencodeEnabled
        case .gemini: return geminiEnabled
        case .antigravity: return antigravityEnabled
        case .copilot: return copilotEnabled
        case .qwen: return qwenEnabled
        case .cursor: return cursorEnabled
        }
    }

    func refreshOverview(force: Bool = false) async {
        await refresh(scope: .overview, force: force)
    }

    func refresh(scope: RefreshScope, force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        let enabled = Set(SourceCatalog.entries.map(\.source).filter(isSourceEnabled))
        let plan = RefreshPlan.make(scope: scope, enabledSources: enabled)
        let coordinator = RefreshCoordinator { [weak self] operation, force in
            await self?.executeRefresh(operation, force: force)
        }
        if case .scheduled = scope {
            await scheduledRefreshBatch.runIfIdle {
                await coordinator.refresh(plan: plan, force: force)
            }
        } else {
            await coordinator.refresh(plan: plan, force: force)
        }
    }

    private func executeRefresh(_ operation: RefreshOperation, force: Bool) async {
        switch operation {
        case .deepseekBalance: await loadBalance(force: force)
        case .kimiQuota: await loadKimiQuota(force: force)
        case .zhipuQuota: await loadZhipuQuota(force: force)
        case .arkPlanQuota: await loadArkPlanQuota(force: force)
        case .antigravityQuota: await loadAntigravityQuota(force: force)
        case .usage(let source):
            switch source {
            case .deepseek: await loadUsage(force: force)
            case .claude: await loadClaude(force: force)
            case .codex: await loadCodex(force: force)
            case .kimi: await loadKimi(force: force)
            case .opencode: await loadOpenCode(force: force)
            case .gemini: await loadGemini(force: force)
            case .antigravity: await loadAntigravity(force: force)
            case .copilot: await loadCopilot(force: force)
            case .qwen: await loadQwen(force: force)
            case .cursor: await loadCursor(force: force)
            }
        }
    }

    nonisolated static func enabledRefreshSources(
        deepseek: Bool,
        claude: Bool,
        codex: Bool,
        kimi: Bool,
        opencode: Bool,
        gemini: Bool,
        antigravity: Bool = false,
        copilot: Bool,
        qwen: Bool = false,
        cursor: Bool
    ) -> [RefreshSource] {
        let enabled: [HistorySource: Bool] = [
            .deepseek: deepseek, .claude: claude, .codex: codex, .kimi: kimi,
            .opencode: opencode, .gemini: gemini, .antigravity: antigravity,
            .copilot: copilot, .qwen: qwen, .cursor: cursor,
        ]
        return SourceCatalog.entries.map(\.source).filter { enabled[$0] == true }
    }

    // 设置用量结果（token 同步成功后由外部注入）
    func applyUsage(_ usage: UsageResult) {
        self.usage = usage
        self.usageState = .ok
    }

    func clearUsage() {
        usage = nil
        usageState = .noKey
    }

    // MARK: - 本地源加载（Claude / Codex / Kimi / OpenCode / Gemini / Copilot / Qwen / Cursor）

    // 缓存新鲜（loadedAt 在 TTL 内）且非强制时直接返回，不触发重扫。
    // 跨天额外失效：00:00 后即使在 TTL 内，"今日"数据也已过期（昨天的），
    // 强制重扫让今日卡归零，避免午夜后看到昨天的今日用量。
    private func isFresh(_ loadedAt: Date?) -> Bool {
        guard let loadedAt else { return false }
        let cal = Calendar.current
        guard cal.isDate(loadedAt, inSameDayAs: Date()) else { return false }
        return Date().timeIntervalSince(loadedAt) < Self.sourceTTL
    }

    func localCollectionRevision(for source: HistorySource) -> UInt {
        localCollectionVersions.configurationRevision(for: source)
    }

    private func invalidateLocalCollection(_ source: HistorySource) {
        localCollectionVersions.invalidate(source)
        switch source {
        case .claude: claude.loadedAt = nil
        case .codex: codex.loadedAt = nil
        case .kimi: kimi.loadedAt = nil
        case .opencode: opencode.loadedAt = nil
        case .gemini: gemini.loadedAt = nil
        case .antigravity: antigravity.loadedAt = nil
        case .copilot: copilot.loadedAt = nil
        case .qwen: qwen.loadedAt = nil
        case .deepseek, .cursor: break
        }
    }

    private func acceptsLocalCollection(_ source: HistorySource, requestRevision: UInt?) -> Bool {
        let enabled: Bool
        switch source {
        case .claude: enabled = claudeEnabled
        case .codex: enabled = codexEnabled
        case .kimi: enabled = kimiEnabled
        case .opencode: enabled = opencodeEnabled
        case .gemini: enabled = geminiEnabled
        case .antigravity: enabled = antigravityEnabled
        case .copilot: enabled = copilotEnabled
        case .qwen: enabled = qwenEnabled
        case .deepseek, .cursor: return false
        }
        return enabled && (requestRevision == nil || requestRevision == localCollectionRevision(for: source))
    }

    func backfillCollectionTicket(for source: HistorySource) -> LocalCollectionVersions.BackfillTicket {
        localCollectionVersions.ticket(for: source)
    }

    func acceptsBackfillCollection(_ ticket: LocalCollectionVersions.BackfillTicket) -> Bool {
        acceptsLocalCollection(ticket.source, requestRevision: ticket.configuration)
            && localCollectionVersions.isCurrent(ticket)
    }

    // 失败只更新采集状态，不清最后成功快照，也不触碰任何历史。失败时同样
    // 记下刷新时间，避免面板复查形成重扫循环；用户强制刷新仍可立即重试。
    @discardableResult
    func acceptLocalCollectionFailure(
        _ source: HistorySource, message: String, requestRevision: UInt? = nil
    ) -> Bool {
        guard acceptsLocalCollection(source, requestRevision: requestRevision) else { return false }
        let now = Date()
        switch source {
        case .claude: claude.error = message; claude.loadedAt = now
        case .codex: codex.error = message; codex.loadedAt = now
        case .kimi: kimi.error = message; kimi.loadedAt = now
        case .opencode: opencode.error = message; opencode.loadedAt = now
        case .gemini: gemini.error = message; gemini.loadedAt = now
        case .antigravity: antigravity.error = message; antigravity.loadedAt = now
        case .copilot: copilot.error = message; copilot.loadedAt = now
        case .qwen: qwen.error = message; qwen.loadedAt = now
        case .deepseek, .cursor: return false
        }
        return true
    }

    func loadClaude(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard claudeEnabled, ClaudeUsage.isAvailable else { return }
        if !force, !claudeRefresh.isRefreshing, isFresh(claude.loadedAt) { return }
        guard claudeRefresh.request(force: force) else {
            await claudeRefreshCompletion.wait()
            return
        }
        claude.loading = true
        defer {
            claude.loading = false
            requestStatusRefresh()
            claudeRefreshCompletion.resumeAll()
        }

        while true {
            claude.proc = ProcessStatus.claude()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .claude)
            let r = await Task.detached(priority: .userInitiated) { ClaudeUsage.load() }.value
            CollectAttemptLog.record(.init(
                source: .claude, startedAt: collectStarted,
                finishedAt: Date(), failure: r.readError.map(CollectAttemptLog.failureSummary)))
            collectRevision &+= 1
            acceptClaudeCollection(r, requestRevision: requestRevision)

            await flushHistoryWrites()
            guard claudeRefresh.finish() else { break }
            guard claudeEnabled, ClaudeUsage.isAvailable else {
                claudeRefresh.cancel()
                break
            }
        }
    }

    // 读取失败的部分聚合不能成为权威快照。保留最后成功结果及两份历史，
    // 失败也保留刷新间隔，防止状态栏自动复查形成循环；手动刷新可立即重试。
    @discardableResult
    func acceptClaudeCollection(_ result: ClaudeUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.claude, requestRevision: requestRevision) else { return false }
        guard result.isAuthoritative else {
            acceptLocalCollectionFailure(.claude, message: result.readError ?? "Claude 本地会话读取失败",
                                         requestRevision: requestRevision)
            return false
        }
        claude.result = result
        claude.error = nil
        claude.loadedAt = Date()
        localCollectionVersions.acceptedLive(.claude)
        persistCollectionHistory(.claude, days: Self.claudeHistoryDays(from: result),
                           dayModels: result.dayModels, daySkills: result.daySkills,
                           daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptCodexCollection(_ result: CodexUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.codex, requestRevision: requestRevision) else { return false }
        guard result.isAuthoritative else {
            acceptLocalCollectionFailure(.codex, message: result.readError ?? "Codex 本地会话读取失败",
                                         requestRevision: requestRevision)
            return false
        }
        codex.result = result
        codex.error = nil
        codex.loadedAt = Date()
        localCollectionVersions.acceptedLive(.codex)
        persistCollectionHistory(.codex, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        },
                           dayModels: result.dayModels, daySkills: result.daySkills,
                           daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptKimiCollection(_ result: KimiUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.kimi, requestRevision: requestRevision) else { return false }
        kimi.result = result
        kimi.error = nil
        kimi.loadedAt = Date()
        localCollectionVersions.acceptedLive(.kimi)
        persistCollectionHistory(.kimi, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }, dayModels: result.dayModels, daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptOpenCodeCollection(_ result: OpenCodeUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.opencode, requestRevision: requestRevision) else { return false }
        opencode.result = result
        opencode.error = nil
        opencode.loadedAt = Date()
        localCollectionVersions.acceptedLive(.opencode)
        persistCollectionHistory(.opencode, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }, dayModels: result.dayModels, daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptGeminiCollection(_ result: GeminiUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.gemini, requestRevision: requestRevision) else { return false }
        gemini.result = result
        gemini.error = nil
        gemini.loadedAt = Date()
        localCollectionVersions.acceptedLive(.gemini)
        persistCollectionHistory(.gemini, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }, dayModels: result.dayModels, daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptAntigravityCollection(_ result: AntigravityUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.antigravity, requestRevision: requestRevision) else { return false }
        antigravity.result = result
        antigravity.error = nil
        antigravity.loadedAt = Date()
        localCollectionVersions.acceptedLive(.antigravity)
        persistCollectionHistory(.antigravity, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }, dayModels: result.dayModels, daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptCopilotCollection(_ result: CopilotUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.copilot, requestRevision: requestRevision) else { return false }
        copilot.result = result
        copilot.error = nil
        copilot.loadedAt = Date()
        localCollectionVersions.acceptedLive(.copilot)
        persistCollectionHistory(.copilot, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        },
                           dayModels: result.dayModels, daySkills: result.daySkills,
                           daySessions: result.daySessions)
        return true
    }

    @discardableResult
    func acceptQwenCollection(_ result: QwenCodeUsageResult, requestRevision: UInt? = nil) -> Bool {
        guard acceptsLocalCollection(.qwen, requestRevision: requestRevision) else { return false }
        qwen.result = result
        qwen.error = nil
        qwen.loadedAt = Date()
        localCollectionVersions.acceptedLive(.qwen)
        persistCollectionHistory(.qwen, days: result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }, dayModels: result.dayModels, daySessions: result.daySessions)
        return true
    }

    // 按天明细与 HistoryStore 同口径落盘：模型 Token、Skill 次数与会话数
    // 合成 SourceDayDetail。权威重扫的来源（与 HistoryStore.reconcile 对应）
    // 会删除窗口内已确认无任何明细的天。
    private func persistCollectionHistory(
        _ source: HistorySource,
        days: [HistoryPersistenceCoordinator.Day],
        dayModels: [String: [String: ModelTokenTally]],
        daySkills: [String: [String: Int]] = [:],
        daySessions: [String: Int] = [:]
    ) {
        let persistence = historyPersistence
        let models = Self.modelDays(dayModels: dayModels, daySkills: daySkills, daySessions: daySessions)
        enqueueHistoryWrite(destinations: [.daily(source), .models(source)]) {
            try persistence.write(
                source, days: days,
                modelDays: models,
                authoritative: SourceCatalog.descriptor(for: source).historyAuthority == .replaceConfirmedEmpty)
        }
    }

    func persistDailyHistory(
        _ source: HistorySource, days: [HistoryPersistenceCoordinator.Day], authoritative: Bool
    ) {
        let persistence = historyPersistence
        enqueueHistoryWrite(destinations: [.daily(source)]) {
            do { return try persistence.writeDaily(source, days, authoritative) }
            catch {
                throw HistoryPersistenceCoordinator.WriteFailure(
                    destination: .daily(source), historyMayHaveChanged: false)
            }
        }
    }

    @discardableResult
    private func enqueueHistoryWrite(
        destinations: [HistoryPersistenceCoordinator.Destination],
        shouldWrite: @escaping () -> Bool = { true },
        operation: @escaping () throws -> Bool
    ) -> Task<Result<Bool, Error>, Never> {
        historyWritesInFlight += 1
        return historyWrites.enqueue(shouldWrite: shouldWrite, onSkip: { [self] in
            historyWritesInFlight -= 1
        }, operation: operation) { [self] result in
            historyWritesInFlight -= 1
            applyHistoryWriteOutcome(result, destinations: destinations)
        }
    }

    func flushHistoryWrites() async { await historyWrites.flush() }

    func readPersistedHistory() async throws -> HistorySnapshotReader.Snapshot {
        try await historyWrites.read {
            HistorySnapshotReader.Snapshot(
                daily: try HistoryStore.allChecked(now: Date()),
                models: try ModelUsageHistoryStore.shared.allChecked())
        }
    }

    private func applyHistoryWriteOutcome(
        _ result: Result<Bool, Error>, destinations: [HistoryPersistenceCoordinator.Destination]
    ) {
        let recovered = destinations.contains { historyWriteFailures.contains($0) }
        let changed: Bool
        switch result {
        case .success(let didChange):
            destinations.forEach { historyWriteFailures.remove($0) }
            changed = didChange || recovered
        case .failure(let error):
            let failure = error as? HistoryPersistenceCoordinator.WriteFailure
            if let destination = failure?.destination ?? destinations.first {
                historyWriteFailures.insert(destination)
            }
            changed = failure?.historyMayHaveChanged ?? true
        }
        updateHistoryPersistenceError()
        // 不为未变化的成功刷新重读全部历史；部分提交/错误恢复仍必须重读。
        if changed { historyRevision &+= 1 }
    }

    func reportHistoryReadOutcome(succeeded: Bool) {
        historyReadFailed = !succeeded
        updateHistoryPersistenceError()
    }

    private func updateHistoryPersistenceError() {
        historyPersistenceError = historyWriteFailures.isEmpty && !historyReadFailed ? nil
            : "本地历史读写失败，当前采集结果仍然可用；下次刷新将重试"
    }

    private static func modelDays(
        dayModels: [String: [String: ModelTokenTally]], daySkills: [String: [String: Int]],
        daySessions: [String: Int]
    ) -> [String: SourceDayDetail] {
        var days: [String: SourceDayDetail] = [:]
        for date in Set(dayModels.keys).union(daySkills.keys).union(daySessions.keys) {
            days[date] = SourceDayDetail(models: dayModels[date] ?? [:],
                                        skills: daySkills[date] ?? [:], sessions: daySessions[date] ?? 0)
        }
        return days
    }

    func recordBackfillHistory(
        _ source: HistorySource,
        days: [HistoryPersistenceCoordinator.Day],
        dayModels: [String: [String: ModelTokenTally]],
        daySkills: [String: [String: Int]] = [:],
        daySessions: [String: Int] = [:],
        ticket: LocalCollectionVersions.BackfillTicket
    ) async throws -> Bool {
        guard ticket.source == source else { return false }
        let persistence = historyPersistence
        let models = Self.modelDays(dayModels: dayModels, daySkills: daySkills, daySessions: daySessions)
        let task = enqueueHistoryWrite(destinations: [.daily(source), .models(source)], shouldWrite: { [self] in
            acceptsBackfillCollection(ticket)
        }) {
            try persistence.write(source, days: days, modelDays: models,
                authoritative: SourceCatalog.descriptor(for: source).historyAuthority == .replaceConfirmedEmpty)
        }
        _ = try await task.value.get()
        return acceptsBackfillCollection(ticket)
    }

    // 启动后低优先级调用（见 DetailBackfill）：把实时 7 天窗之外的本地会话
    // 回填进日汇总与按天明细，让 30D/全部 在升级当天就有一致回溯。加载逐来源串行、
    // utility 优先级，不与实时刷新抢主线程；任一来源失败只跳过该来源。
    func backfillModelDetail(now: Date = Date()) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        let todayKey = DateUtil.key(now)
        guard DetailBackfill.shouldRun(
            markerDay: ConfigStore.shared.lastModelDetailBackfillDay,
            todayKey: todayKey, markerVersion: ConfigStore.shared.modelDetailBackfillVersion
        ) else { return }

        let sources = SourceCatalog.modelDetailSources.filter {
            isSourceEnabled($0) && SourceCatalog.descriptor(for: $0).isAvailable()
        }
        guard !sources.isEmpty else { return }
        let report = await DetailBackfill.run(sources: sources) { source in
            try await self.backfillModelDetail(source, now: now, windowDays: DetailBackfill.windowDays)
        }
        if report.shouldMarkCompleted {
            ConfigStore.shared.lastModelDetailBackfillDay = todayKey
            ConfigStore.shared.modelDetailBackfillVersion = DetailBackfill.storageVersion
        }
    }

    private func backfillModelDetail(
        _ source: HistorySource, now: Date, windowDays: Int
    ) async throws -> DetailBackfill.AttemptOutcome {
        let ticket = backfillCollectionTicket(for: source)
        guard acceptsBackfillCollection(ticket) else { return .superseded }
        switch source {
        case .claude:
            let r = await Task.detached(priority: .utility) {
                ClaudeUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard r.isAuthoritative else { return .failed }
            guard try await recordBackfillHistory(.claude, days: Self.claudeHistoryDays(from: r),
                               dayModels: r.dayModels, daySkills: r.daySkills,
                               daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .codex:
            let r = await Task.detached(priority: .utility) {
                CodexUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard r.isAuthoritative else { return .failed }
            guard try await recordBackfillHistory(.codex, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                               dayModels: r.dayModels, daySkills: r.daySkills,
                               daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .kimi:
            let r = try await Task.detached(priority: .utility) {
                try KimiUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.kimi, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .opencode:
            let r = try await Task.detached(priority: .utility) {
                try OpenCodeUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.opencode, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .gemini:
            let r = try await Task.detached(priority: .utility) {
                try GeminiUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.gemini, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .antigravity:
            let r = try await Task.detached(priority: .utility) {
                try AntigravityUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.antigravity, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .copilot:
            let r = try await Task.detached(priority: .utility) {
                try CopilotUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.copilot, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels, daySkills: r.daySkills,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .qwen:
            let r = try await Task.detached(priority: .utility) {
                try QwenCodeUsage.load(now: now, windowDays: windowDays)
            }.value
            guard acceptsBackfillCollection(ticket) else { return .superseded }
            guard try await recordBackfillHistory(.qwen, days: r.days.map { ($0.date, $0.totalTokens, nil) },
                                   dayModels: r.dayModels,
                                   daySessions: r.daySessions, ticket: ticket)
            else { return .superseded }
        case .deepseek, .cursor:
            return .superseded
        }
        return .succeeded
    }

    nonisolated static func claudeHistoryDays(
        from result: ClaudeUsageResult
    ) -> [(date: String, totalTokens: Int, cost: Double?)] {
        result.days.map {
            (date: $0.date, totalTokens: $0.totalTokens, cost: nil)
        }
    }

    func loadCodex(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard codexEnabled, CodexUsage.isAvailable || codexLiveQuotaEnabled else { return }
        if !force, !codexRefresh.isRefreshing,
           (!CodexUsage.isAvailable || isFresh(codex.loadedAt)),
           (!codexLiveQuotaEnabled || isFresh(codexLiveQuotaLoadedAt)) { return }
        guard codexRefresh.request(force: force) else {
            await codexRefreshCompletion.wait()
            return
        }
        codex.loading = true
        defer {
            codex.loading = false
            requestStatusRefresh()
            codexRefreshCompletion.resumeAll()
        }

        while true {
            codex.proc = ProcessStatus.codex()
            // 本地扫描与官方实时配额并行；实时拿到就替换配额卡（用量统计仍是本地）
            // 采集计时只覆盖本地扫描(await local),不含网络等待。
            let collectStarted = Date()
            let localAvailable = CodexUsage.isAvailable
            let localRequestRevision = localCollectionRevision(for: .codex)
            async let local: CodexUsageResult? = Task.detached(priority: .userInitiated) {
                localAvailable ? CodexUsage.load() : nil
            }.value
            let requestedLiveQuota = codexLiveQuotaEnabled
            let requestRevision = codexLiveQuotaRevision
            async let live = CodexUsage.fetchLiveRateLimits(enabled: requestedLiveQuota)
            if let result = await local {
                CollectAttemptLog.record(.init(
                    source: .codex, startedAt: collectStarted,
                    finishedAt: Date(), failure: result.readError.map(CollectAttemptLog.failureSummary)))
                collectRevision &+= 1
                acceptCodexCollection(result, requestRevision: localRequestRevision)
            }
            acceptCodexLiveQuota(await live, requestRevision: requestRevision, wasEnabled: requestedLiveQuota)

            await flushHistoryWrites()
            guard codexRefresh.finish() else { break }
            guard codexEnabled, CodexUsage.isAvailable || codexLiveQuotaEnabled else {
                codexRefresh.cancel()
                break
            }
        }
    }

    @discardableResult
    func acceptCodexLiveQuota(
        _ limits: [CodexRateLimits]?, requestRevision: UInt, wasEnabled: Bool
    ) -> Bool {
        guard codexEnabled, wasEnabled, codexLiveQuotaEnabled,
              requestRevision == codexLiveQuotaRevision else { return false }
        guard let limits else {
            // 查询失败保留上次实时结果（与 Kimi/智谱同款 last-good）：TTL 内
            // 不降级到本地被动快照，loadedAt 不刷新，下一次刷新仍会重试；
            // 超过 TTL 由兜底任务清空，回退被动快照。
            scheduleCodexLiveQuotaExpiry()
            return true
        }
        codexLiveRateLimits = limits.filter { $0.primary != nil || $0.secondary != nil }
        codexLiveQuotaLoadedAt = Date()
        codexLiveQuotaSucceededAt = Date()
        cancelCodexLiveQuotaExpiry()
        return true
    }

    private func scheduleCodexLiveQuotaExpiry() {
        guard let succeededAt = codexLiveQuotaSucceededAt else { return }
        cancelCodexLiveQuotaExpiry()
        let expiresAt = succeededAt.addingTimeInterval(Self.codexLiveQuotaLastGoodTTL)
        let delay = max(expiresAt.timeIntervalSinceNow, 0)
        let nanoseconds = UInt64(min(delay, Double(UInt64.max) / 1_000_000_000) * 1_000_000_000)
        codexLiveQuotaExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            guard self.codexLiveQuotaSucceededAt == succeededAt,
                  Date() >= expiresAt
            else { return }
            self.clearCodexLiveQuota()
        }
    }

    private func cancelCodexLiveQuotaExpiry() {
        codexLiveQuotaExpiryTask?.cancel()
        codexLiveQuotaExpiryTask = nil
    }

    private func clearCodexLiveQuota() {
        codexLiveRateLimits = []
        codexLiveQuotaLoadedAt = nil
        codexLiveQuotaSucceededAt = nil
        cancelCodexLiveQuotaExpiry()
    }

    func loadKimi(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard kimiEnabled, KimiUsage.isAvailable else { return }
        if !force, !kimiRefresh.isRefreshing, isFresh(kimi.loadedAt) { return }
        guard kimiRefresh.request(force: force) else {
            await kimiRefreshCompletion.wait()
            return
        }
        kimi.loading = true
        defer {
            kimi.loading = false
            kimiRefreshCompletion.resumeAll()
        }

        while true {
            kimi.proc = ProcessStatus.kimi()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .kimi)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try KimiUsage.load()
                }.value
                acceptKimiCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .kimi, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? KimiUsageError)?.errorDescription
                    ?? "Kimi Code 本地用量暂不可用"
                acceptLocalCollectionFailure(.kimi, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .kimi, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard kimiRefresh.finish() else { break }
            guard kimiEnabled, KimiUsage.isAvailable else {
                kimiRefresh.cancel()
                break
            }
        }
    }

    func loadOpenCode(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard opencodeEnabled, OpenCodeUsage.isAvailable else { return }
        if !force, !opencodeRefresh.isRefreshing, isFresh(opencode.loadedAt) { return }
        guard opencodeRefresh.request(force: force) else {
            await opencodeRefreshCompletion.wait()
            return
        }
        opencode.loading = true
        defer {
            opencode.loading = false
            opencodeRefreshCompletion.resumeAll()
        }

        while true {
            opencode.proc = ProcessStatus.opencode()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .opencode)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try OpenCodeUsage.load()
                }.value
                acceptOpenCodeCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .opencode, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? OpenCodeUsageError)?.errorDescription
                    ?? error.localizedDescription
                acceptLocalCollectionFailure(.opencode, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .opencode, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard opencodeRefresh.finish() else { break }
            guard opencodeEnabled, OpenCodeUsage.isAvailable else {
                opencodeRefresh.cancel()
                break
            }
        }
    }

    func loadGemini(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard geminiEnabled, GeminiUsage.isAvailable else { return }
        if !force, !geminiRefresh.isRefreshing, isFresh(gemini.loadedAt) { return }
        guard geminiRefresh.request(force: force) else {
            await geminiRefreshCompletion.wait()
            return
        }
        gemini.loading = true
        defer {
            gemini.loading = false
            geminiRefreshCompletion.resumeAll()
        }

        while true {
            gemini.proc = ProcessStatus.gemini()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .gemini)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try GeminiUsage.load()
                }.value
                acceptGeminiCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .gemini, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? GeminiUsageError)?.errorDescription
                    ?? error.localizedDescription
                acceptLocalCollectionFailure(.gemini, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .gemini, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard geminiRefresh.finish() else { break }
            guard geminiEnabled, GeminiUsage.isAvailable else {
                geminiRefresh.cancel()
                break
            }
        }
    }

    func loadAntigravity(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard antigravityEnabled, AntigravityUsage.isAvailable else { return }
        if !force, !antigravityRefresh.isRefreshing, isFresh(antigravity.loadedAt) { return }
        guard antigravityRefresh.request(force: force) else {
            await antigravityRefreshCompletion.wait()
            return
        }
        antigravity.loading = true
        defer {
            antigravity.loading = false
            antigravityRefreshCompletion.resumeAll()
        }

        while true {
            antigravity.proc = ProcessStatus.antigravity()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .antigravity)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try AntigravityUsage.load()
                }.value
                acceptAntigravityCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .antigravity, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? AntigravityUsageError)?.errorDescription
                    ?? error.localizedDescription
                acceptLocalCollectionFailure(.antigravity, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .antigravity, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard antigravityRefresh.finish() else { break }
            guard antigravityEnabled, AntigravityUsage.isAvailable else {
                antigravityRefresh.cancel()
                break
            }
        }
    }

    func loadCopilot(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard copilotEnabled, CopilotUsage.isAvailable else { return }
        if !force, !copilotRefresh.isRefreshing, isFresh(copilot.loadedAt) { return }
        guard copilotRefresh.request(force: force) else {
            await copilotRefreshCompletion.wait()
            return
        }
        copilot.loading = true
        defer {
            copilot.loading = false
            copilotRefreshCompletion.resumeAll()
        }

        while true {
            copilot.proc = ProcessStatus.copilot()
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .copilot)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try CopilotUsage.load()
                }.value
                acceptCopilotCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .copilot, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? CopilotUsageError)?.errorDescription
                    ?? error.localizedDescription
                acceptLocalCollectionFailure(.copilot, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .copilot, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard copilotRefresh.finish() else { break }
            guard copilotEnabled, CopilotUsage.isAvailable else {
                copilotRefresh.cancel()
                break
            }
        }
    }

    func loadQwen(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        guard qwenEnabled, QwenCodeUsage.isAvailable || qwen.result != nil else { return }
        await refreshQwen(force: force, load: { try QwenCodeUsage.load() })
    }

    func refreshQwen(
        force: Bool = false, load: @escaping @Sendable () throws -> QwenCodeUsageResult
    ) async {
        guard qwenEnabled else { return }
        if !force, !qwenRefresh.isRefreshing, isFresh(qwen.loadedAt) { return }
        guard qwenRefresh.request(force: force) else {
            await qwenRefreshCompletion.wait()
            return
        }
        qwen.loading = true
        defer {
            qwen.loading = false
            qwenRefreshCompletion.resumeAll()
        }

        while true {
            if !RuntimeEnvironment.isIsolated { qwen.proc = ProcessStatus.qwen() }
            let collectStarted = Date()
            let requestRevision = localCollectionRevision(for: .qwen)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try load()
                }.value
                acceptQwenCollection(result, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .qwen, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? QwenCodeUsageError)?.errorDescription
                    ?? "Qwen Code 本地用量暂不可用"
                acceptLocalCollectionFailure(.qwen, message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .qwen, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard qwenRefresh.finish() else { break }
            guard qwenEnabled else {
                qwenRefresh.cancel()
                break
            }
        }
    }

    func loadCursor(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        await refreshCursor(force: force, available: { CursorUsage.isAvailable }, load: { try await CursorUsage.load() })
    }

    // 可注入的异步边界用于验证延迟响应；生产入口仍先执行隔离/权限门禁。
    func refreshCursor(
        force: Bool = false, available: @escaping () -> Bool,
        load: @escaping () async throws -> CursorUsageResult
    ) async {
        guard cursorEnabled, available() else { return }
        if !force, !cursorRefresh.isRefreshing, isFresh(cursor.loadedAt) { return }
        guard cursorRefresh.request(force: force) else {
            await cursorRefreshCompletion.wait()
            return
        }
        cursor.loading = true
        defer {
            cursor.loading = false
            cursorRefreshCompletion.resumeAll()
        }

        while true {
            cursor.proc = ProcessStatus.cursor()
            cursor.error = nil
            let collectStarted = Date()
            let requestRevision = cursorCollectionRevision
            do {
                let r = try await load()
                acceptCursorCollection(r, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .cursor, startedAt: collectStarted,
                    finishedAt: Date(), failure: nil))
            } catch {
                let message = (error as? CursorUsageError)?.errorDescription
                    ?? "Cursor 用量读取失败，请稍后重试"
                acceptCursorCollectionFailure(message: message, requestRevision: requestRevision)
                CollectAttemptLog.record(.init(
                    source: .cursor, startedAt: collectStarted, finishedAt: Date(),
                    failure: CollectAttemptLog.failureSummary(message)))
            }
            collectRevision &+= 1

            await flushHistoryWrites()
            guard cursorRefresh.finish() else { break }
            guard cursorEnabled, available() else {
                cursorRefresh.cancel()
                break
            }
        }
    }

    @discardableResult
    func acceptCursorCollection(_ result: CursorUsageResult, requestRevision: UInt) -> Bool {
        guard cursorEnabled, requestRevision == cursorCollectionRevision else { return false }
        cursor.result = result
        cursor.error = nil
        cursor.loadedAt = Date()
        if let tokens = result.todayTokens, let date = result.todayDate {
            persistDailyHistory(.cursor, days: [(date, tokens, nil)], authoritative: true)
        }
        return true
    }

    @discardableResult
    func acceptCursorCollectionFailure(message: String, requestRevision: UInt) -> Bool {
        guard cursorEnabled, requestRevision == cursorCollectionRevision else { return false }
        cursor.error = message
        cursor.loadedAt = Date()
        return true
    }

    // MARK: - 订阅剩余量（只读快照，不写历史）

    func loadKimiQuota(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        if !force, !kimiQuotaRefresh.isRefreshing, isFresh(kimiQuota.loadedAt) { return }
        guard kimiQuotaRefresh.request(force: force) else {
            await kimiQuotaRefreshCompletion.wait()
            return
        }
        kimiQuota.loading = true
        defer {
            kimiQuota.loading = false
            kimiQuotaRefreshCompletion.resumeAll()
        }

        while true {
            let request = accountQuotaConnections.kimiRequest()
            do {
                if let error = request.credentialError { throw error }
                let service = KimiQuotaService()
                let loaded: KimiQuotaResult
                if let credential = request.credential {
                    loaded = try await service.load(apiKey: credential)
                } else {
                    loaded = try await service.load()
                }
                let accepted = accountQuotaConnections.acceptKimiRefresh(loaded, request: request)
                _ = kimiQuotaRefresh.acceptsResult(inputIsCurrent: accepted)
            } catch {
                if kimiQuotaRefresh.acceptsResult(
                    inputIsCurrent: accountQuotaConnections.accepts(request)
                ) {
                    let now = Date()
                    let quotaError = (error as? KimiQuotaError) ?? .officialRequestFailed
                    if !Self.shouldKeepKimiQuotaLastGood(
                        error: quotaError,
                        succeededAt: kimiQuota.succeededAt,
                        now: now
                    ) {
                        cancelKimiQuotaExpiry()
                        kimiQuota.result = nil
                        kimiQuota.succeededAt = nil
                    } else if let succeededAt = kimiQuota.succeededAt {
                        scheduleKimiQuotaExpiry(succeededAt: succeededAt)
                    }
                    kimiQuota.error = (error as? CredentialStoreError)?.errorDescription
                        ?? quotaError.errorDescription
                        ?? "Kimi Code 配额暂不可用"
                    kimiQuota.loadedAt = now
                }
            }

            guard kimiQuotaRefresh.finish() else { break }
        }
    }

    nonisolated static func shouldKeepKimiQuotaLastGood(
        error: KimiQuotaError,
        succeededAt: Date?,
        now: Date
    ) -> Bool {
        guard error.isTransient, let succeededAt else { return false }
        let age = now.timeIntervalSince(succeededAt)
        return age >= 0 && age <= kimiQuotaLastGoodTTL
    }

    private func cancelKimiQuotaExpiry() {
        kimiQuotaExpiryTask?.cancel()
        kimiQuotaExpiryTask = nil
    }

    private func scheduleKimiQuotaExpiry(succeededAt: Date) {
        cancelKimiQuotaExpiry()
        let expiresAt = succeededAt.addingTimeInterval(Self.kimiQuotaLastGoodTTL)
        let delay = max(expiresAt.timeIntervalSinceNow, 0)
        let nanoseconds = UInt64(min(delay, Double(UInt64.max) / 1_000_000_000) * 1_000_000_000)
        kimiQuotaExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            guard self.kimiQuota.succeededAt == succeededAt,
                  Date() >= expiresAt,
                  self.kimiQuota.error != nil
            else { return }
            self.kimiQuota.result = nil
            self.kimiQuota.succeededAt = nil
            self.kimiQuotaExpiryTask = nil
        }
    }

    func loadZhipuQuota(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        if !force, !zhipuQuotaRefresh.isRefreshing, isFresh(zhipuQuota.loadedAt) { return }
        guard zhipuQuotaRefresh.request(force: force) else {
            await zhipuQuotaRefreshCompletion.wait()
            return
        }
        zhipuQuota.loading = true
        defer {
            zhipuQuota.loading = false
            zhipuQuotaRefreshCompletion.resumeAll()
        }

        while true {
            let request = accountQuotaConnections.zhipuRequest()
            if let error = request.credentialError {
                if zhipuQuotaRefresh.acceptsResult(inputIsCurrent: accountQuotaConnections.accepts(request)) {
                    let now = Date()
                    if Self.shouldKeepZhipuQuotaLastGood(error: .requestFailed, succeededAt: zhipuQuota.succeededAt, now: now),
                       let succeededAt = zhipuQuota.succeededAt {
                        scheduleZhipuQuotaExpiry(succeededAt: succeededAt)
                    } else {
                        cancelZhipuQuotaExpiry()
                        zhipuQuota.result = nil
                        zhipuQuota.succeededAt = nil
                    }
                    zhipuQuota.error = error.errorDescription
                    zhipuQuota.loadedAt = now
                }
            } else if let credential = request.credential {
                do {
                    let loaded = try await ZhipuQuotaService().load(
                        apiKey: credential,
                        domain: request.domain
                    )
                    let accepted = accountQuotaConnections.acceptZhipuRefresh(loaded, request: request)
                    _ = zhipuQuotaRefresh.acceptsResult(inputIsCurrent: accepted)
                } catch {
                    if zhipuQuotaRefresh.acceptsResult(
                        inputIsCurrent: accountQuotaConnections.accepts(request)
                    ) {
                        let now = Date()
                        let quotaError = (error as? ZhipuQuotaError) ?? .requestFailed
                        if !Self.shouldKeepZhipuQuotaLastGood(
                            error: quotaError,
                            succeededAt: zhipuQuota.succeededAt,
                            now: now
                        ) {
                            cancelZhipuQuotaExpiry()
                            zhipuQuota.result = nil
                            zhipuQuota.succeededAt = nil
                        } else if let succeededAt = zhipuQuota.succeededAt {
                            scheduleZhipuQuotaExpiry(succeededAt: succeededAt)
                        }
                        zhipuQuota.error = quotaError.errorDescription
                            ?? "智谱配额暂不可用"
                        zhipuQuota.loadedAt = now
                    }
                }
            } else {
                // 未配置 Key 是合法空态：不报错、不请求，只清掉旧快照。
                cancelZhipuQuotaExpiry()
                zhipuQuota.result = nil
                zhipuQuota.succeededAt = nil
                zhipuQuota.error = nil
                zhipuQuota.loadedAt = Date()
            }

            guard zhipuQuotaRefresh.finish() else { break }
        }
    }

    nonisolated static func shouldKeepZhipuQuotaLastGood(
        error: ZhipuQuotaError,
        succeededAt: Date?,
        now: Date
    ) -> Bool {
        guard error.isTransient, let succeededAt else { return false }
        let age = now.timeIntervalSince(succeededAt)
        return age >= 0 && age <= zhipuQuotaLastGoodTTL
    }

    private func cancelZhipuQuotaExpiry() {
        zhipuQuotaExpiryTask?.cancel()
        zhipuQuotaExpiryTask = nil
    }

    private func scheduleZhipuQuotaExpiry(succeededAt: Date) {
        cancelZhipuQuotaExpiry()
        let expiresAt = succeededAt.addingTimeInterval(Self.zhipuQuotaLastGoodTTL)
        let delay = max(expiresAt.timeIntervalSinceNow, 0)
        let nanoseconds = UInt64(min(delay, Double(UInt64.max) / 1_000_000_000) * 1_000_000_000)
        zhipuQuotaExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            guard self.zhipuQuota.succeededAt == succeededAt,
                  Date() >= expiresAt,
                  self.zhipuQuota.error != nil
            else { return }
            self.zhipuQuota.result = nil
            self.zhipuQuota.succeededAt = nil
            self.zhipuQuotaExpiryTask = nil
        }
    }

    private var arkPlanQuotaExpiryTask: Task<Void, Never>?

    func loadArkPlanQuota(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        if !force, !arkPlanQuotaRefresh.isRefreshing, isFresh(arkPlanQuota.loadedAt) { return }
        guard arkPlanQuotaRefresh.request(force: force) else {
            await arkPlanQuotaRefreshCompletion.wait()
            return
        }
        arkPlanQuota.loading = true
        defer {
            arkPlanQuota.loading = false
            arkPlanQuotaRefreshCompletion.resumeAll()
        }

        while true {
            arkPlanQuota.error = nil
            do {
                arkPlanQuota.result = try await ArkPlanQuotaService.load()
                arkPlanQuota.succeededAt = Date()
                cancelArkPlanQuotaExpiry()
            } catch {
                // 与 Kimi/智谱同款 last-good：超时、启动与管道读取这类瞬态故障
                // 在 TTL 内保留上次成功结果（过期由兜底任务清空）；其余错误
                // 代表旧快照不可信，立即清空。
                if let quotaError = error as? ArkPlanQuotaError,
                   Self.shouldKeepArkPlanQuotaLastGood(
                    error: quotaError,
                    succeededAt: arkPlanQuota.succeededAt,
                    now: Date()
                   ), let succeededAt = arkPlanQuota.succeededAt {
                    scheduleArkPlanQuotaExpiry(succeededAt: succeededAt)
                } else {
                    cancelArkPlanQuotaExpiry()
                    arkPlanQuota.result = nil
                    arkPlanQuota.succeededAt = nil
                }
                arkPlanQuota.error = (error as? ArkPlanQuotaError)?.errorDescription
                    ?? "火山方舟套餐额度暂不可用"
            }
            arkPlanQuota.loadedAt = Date()

            guard arkPlanQuotaRefresh.finish() else { break }
        }
    }

    nonisolated static func shouldKeepArkPlanQuotaLastGood(
        error: ArkPlanQuotaError,
        succeededAt: Date?,
        now: Date
    ) -> Bool {
        guard error.isTransient, let succeededAt else { return false }
        let age = now.timeIntervalSince(succeededAt)
        return age >= 0 && age <= arkPlanQuotaLastGoodTTL
    }

    private func cancelArkPlanQuotaExpiry() {
        arkPlanQuotaExpiryTask?.cancel()
        arkPlanQuotaExpiryTask = nil
    }

    private func scheduleArkPlanQuotaExpiry(succeededAt: Date) {
        cancelArkPlanQuotaExpiry()
        let expiresAt = succeededAt.addingTimeInterval(Self.arkPlanQuotaLastGoodTTL)
        let delay = max(expiresAt.timeIntervalSinceNow, 0)
        let nanoseconds = UInt64(min(delay, Double(UInt64.max) / 1_000_000_000) * 1_000_000_000)
        arkPlanQuotaExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            guard self.arkPlanQuota.succeededAt == succeededAt,
                  Date() >= expiresAt,
                  self.arkPlanQuota.error != nil
            else { return }
            self.arkPlanQuota.result = nil
            self.arkPlanQuota.succeededAt = nil
            self.arkPlanQuotaExpiryTask = nil
        }
    }

    private var antigravityQuotaExpiryTask: Task<Void, Never>?

    func loadAntigravityQuota(force: Bool = false) async {
        guard !RuntimeEnvironment.isIsolated else { return }
        if !force, !antigravityQuotaRefresh.isRefreshing, isFresh(antigravityQuota.loadedAt) { return }
        guard antigravityQuotaRefresh.request(force: force) else {
            await antigravityQuotaRefreshCompletion.wait()
            return
        }
        antigravityQuota.loading = true
        defer {
            antigravityQuota.loading = false
            antigravityQuotaRefreshCompletion.resumeAll()
        }

        while true {
            antigravityQuota.error = nil
            do {
                antigravityQuota.result = try await AntigravityQuotaService.load()
                antigravityQuota.succeededAt = Date()
                cancelAntigravityQuotaExpiry()
            } catch {
                if let quotaError = error as? AntigravityQuotaError,
                   Self.shouldKeepAntigravityQuotaLastGood(
                    error: quotaError,
                    succeededAt: antigravityQuota.succeededAt,
                    now: Date()
                   ), let succeededAt = antigravityQuota.succeededAt {
                    scheduleAntigravityQuotaExpiry(succeededAt: succeededAt)
                } else {
                    cancelAntigravityQuotaExpiry()
                    antigravityQuota.result = nil
                    antigravityQuota.succeededAt = nil
                }
                antigravityQuota.error = (error as? AntigravityQuotaError)?.errorDescription
                    ?? "Antigravity 订阅额度暂不可用"
            }
            antigravityQuota.loadedAt = Date()

            guard antigravityQuotaRefresh.finish() else { break }
        }
    }

    nonisolated static func shouldKeepAntigravityQuotaLastGood(
        error: AntigravityQuotaError,
        succeededAt: Date?,
        now: Date
    ) -> Bool {
        guard error.isTransient, let succeededAt else { return false }
        let age = now.timeIntervalSince(succeededAt)
        return age >= 0 && age <= antigravityQuotaLastGoodTTL
    }

    private func cancelAntigravityQuotaExpiry() {
        antigravityQuotaExpiryTask?.cancel()
        antigravityQuotaExpiryTask = nil
    }

    private func scheduleAntigravityQuotaExpiry(succeededAt: Date) {
        cancelAntigravityQuotaExpiry()
        let expiresAt = succeededAt.addingTimeInterval(Self.antigravityQuotaLastGoodTTL)
        let delay = max(expiresAt.timeIntervalSinceNow, 0)
        let nanoseconds = UInt64(min(delay, Double(UInt64.max) / 1_000_000_000) * 1_000_000_000)
        antigravityQuotaExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            guard self.antigravityQuota.succeededAt == succeededAt,
                  Date() >= expiresAt,
                  self.antigravityQuota.error != nil
            else { return }
            self.antigravityQuota.result = nil
            self.antigravityQuota.succeededAt = nil
            self.antigravityQuotaExpiryTask = nil
        }
    }

    func loadSubscriptionQuotas(force: Bool = false) async {
        await refresh(scope: .subscriptions, force: force)
    }

    // 自动刷新定时器，对应原版 setInterval effect
    func rearmTimer() {
        timer?.invalidate()
        timer = nil
        guard autoRefreshEnabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(refreshIntervalSeconds),
                                     repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshEnabledSources() }
        }
    }

    func setRefreshInterval(_ seconds: Int) {
        store.refreshIntervalSeconds = seconds
        refreshIntervalSeconds = store.refreshIntervalSeconds
        rearmTimer()
    }

    func setAutoRefresh(_ enabled: Bool) {
        store.autoRefreshEnabled = enabled
        autoRefreshEnabled = enabled
        rearmTimer()
    }

    func setDeepseekEnabled(_ enabled: Bool) {
        store.deepseekMonitorEnabled = enabled
        deepseekEnabled = enabled
        if enabled { refreshAll(force: true) }
        requestStatusRefresh()
    }

    func setClaudeEnabled(_ enabled: Bool) {
        if claudeEnabled != enabled { invalidateLocalCollection(.claude) }
        store.claudeMonitorEnabled = enabled
        claudeEnabled = enabled
        if enabled { Task { await loadClaude(force: true) } }
        requestStatusRefresh()
    }

    func setCodexEnabled(_ enabled: Bool) {
        if codexEnabled != enabled { invalidateLocalCollection(.codex) }
        store.codexMonitorEnabled = enabled
        codexEnabled = enabled
        codexLiveQuotaRevision &+= 1
        clearCodexLiveQuota()
        if enabled { Task { await loadCodex(force: true) } }
        requestStatusRefresh()
    }

    func setCodexLiveQuotaEnabled(_ enabled: Bool) {
        store.codexLiveQuotaEnabled = enabled
        codexLiveQuotaEnabled = enabled
        codexLiveQuotaRevision &+= 1
        clearCodexLiveQuota()
        codex.loadedAt = nil
        if codexEnabled { Task { await loadCodex(force: true) } }
        requestStatusRefresh()
    }

    func setKimiEnabled(_ enabled: Bool) {
        if kimiEnabled != enabled { invalidateLocalCollection(.kimi) }
        store.kimiMonitorEnabled = enabled
        kimiEnabled = enabled
        requestStatusRefresh()
        if enabled {
            Task { await loadKimi(force: true) }
        }
    }

    func connectKimiCode(key: String) async throws -> AccountQuotaConnectionOutcome<KimiQuotaResult> {
        try await accountQuotaConnections.connectKimi(key: key)
    }

    func connectZhipu(key: String) async throws -> AccountQuotaConnectionOutcome<ZhipuQuotaResult> {
        try await accountQuotaConnections.connectZhipu(key: key)
    }

    func clearKimiCodeConnection() async throws -> AccountQuotaConnectionOutcome<String> {
        guard try accountQuotaConnections.clearKimi() else { return .isolated }
        let request = accountQuotaConnections.kimiRequest()
        await loadKimiQuota(force: true)
        guard accountQuotaConnections.accepts(request) else { return .superseded }
        return .completed(kimiQuota.result == nil
            ? (kimiQuota.error ?? "未获得本机 Kimi Code 配额")
            : "已切换为本机 Kimi Code 配额接口")
    }

    func clearZhipuConnection() throws -> AccountQuotaConnectionOutcome<Void> {
        guard try accountQuotaConnections.clearZhipu() else { return .isolated }
        return .completed(())
    }

    func setZhipuQuotaDomain(_ domain: ZhipuQuotaDomain) {
        guard accountQuotaConnections.setZhipuDomain(domain) else { return }
        if accountQuotaConnections.zhipuRequest().credential != nil {
            Task { await loadZhipuQuota(force: true) }
        }
    }

    private func replaceKimiQuota(_ result: KimiQuotaResult?) {
        cancelKimiQuotaExpiry()
        let now = result == nil ? nil : Date()
        kimiQuota.result = result
        kimiQuota.loadedAt = now
        kimiQuota.succeededAt = now
        kimiQuota.error = nil
    }

    private func replaceZhipuQuota(_ result: ZhipuQuotaResult?) {
        cancelZhipuQuotaExpiry()
        let now = result == nil ? nil : Date()
        zhipuQuota.result = result
        zhipuQuota.loadedAt = now
        zhipuQuota.succeededAt = now
        zhipuQuota.error = nil
    }

    func setOpenCodeEnabled(_ enabled: Bool) {
        if opencodeEnabled != enabled { invalidateLocalCollection(.opencode) }
        store.opencodeMonitorEnabled = enabled
        opencodeEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadOpenCode(force: true) } }
    }

    func setGeminiEnabled(_ enabled: Bool) {
        if geminiEnabled != enabled { invalidateLocalCollection(.gemini) }
        store.geminiMonitorEnabled = enabled
        geminiEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadGemini(force: true) } }
    }

    func setAntigravityEnabled(_ enabled: Bool) {
        if antigravityEnabled != enabled { invalidateLocalCollection(.antigravity) }
        store.antigravityMonitorEnabled = enabled
        antigravityEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadAntigravity(force: true) } }
    }

    func setCopilotEnabled(_ enabled: Bool) {
        if copilotEnabled != enabled { invalidateLocalCollection(.copilot) }
        store.copilotMonitorEnabled = enabled
        copilotEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadCopilot(force: true) } }
    }

    func setQwenEnabled(_ enabled: Bool) {
        if qwenEnabled != enabled { invalidateLocalCollection(.qwen) }
        store.qwenMonitorEnabled = enabled
        qwenEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadQwen(force: true) } }
    }

    func setCursorEnabled(_ enabled: Bool) {
        cursorCollectionRevision &+= 1
        cursor.loadedAt = nil
        store.cursorMonitorEnabled = enabled
        cursorEnabled = enabled
        requestStatusRefresh()
        if enabled { Task { await loadCursor(force: true) } }
    }

    func setClaudeDailyLimit(_ limitM: Int) {
        store.claudeDailyTokenLimitM = limitM
        claudeDailyLimitM = limitM
        requestStatusRefresh()
    }

    func setMenubarInfoMode(_ mode: String) {
        store.menubarInfoMode = mode
        menubarInfoMode = mode
        requestStatusRefresh()
    }

    private func requestStatusRefresh() {
        NotificationCenter.default.post(name: .statusRefreshRequested, object: nil)
    }

}

// 单个本地源的缓存状态：数据 + 加载时刻（判新鲜度）+ 加载中标志 +
// 进程运行快照 + 错误文案。loadedAt 为 nil 表示从未加载。
struct SourceCache<T> {
    var result: T?
    var loadedAt: Date?
    var loading: Bool = false
    var proc = ProcessStatus.Snapshot(running: false, count: 0)
    var error: String?
}

// 配额快照不对应一个 Agent 进程，所以不复用带 proc 的 SourceCache。
struct QuotaCache<T> {
    var result: T?
    var loadedAt: Date?
    var succeededAt: Date?
    var loading: Bool = false
    var error: String?
}
