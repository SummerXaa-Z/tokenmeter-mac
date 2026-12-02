import Foundation

// Qwen Code 用量采集：纯本地、只读 ~/.qwen/usage_record.jsonl。
//
// Qwen Code 自身在 Session 结束时把模型级聚合写入这份文件。记录不含对话正文，
// 因此这里不需要打开 projects/**/chats 下的原始会话。官方口径中 inputTokens
// 包含 cachedTokens；TokenMeter 展示时拆成非缓存输入 + 缓存命中，避免重复计算。
// Qwen 当前没有持久化 cache creation，故该维度保持 0，不做推断。

struct QwenCodeDayUsage: Equatable, Identifiable {
    let date: String
    var inputTokens = 0
    var cachedInputTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0
    var messageCount = 0
    var sessionCount = 0

    var id: String { date }
    var totalTokens: Int {
        qwenSaturatedSum(inputTokens, cachedInputTokens, outputTokens, reasoningTokens)
    }
    var cacheHitRate: Double? {
        let prompt = qwenSaturatedSum(inputTokens, cachedInputTokens)
        guard prompt > 0 else { return nil }
        return Double(cachedInputTokens) / Double(prompt) * 100
    }
}

struct QwenCodeModelUsage: Equatable, Identifiable {
    let model: String
    var inputTokens = 0
    var cachedInputTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0
    var messageCount = 0

    var id: String { model }
    var totalTokens: Int {
        qwenSaturatedSum(inputTokens, cachedInputTokens, outputTokens, reasoningTokens)
    }
}

struct QwenCodeHourUsage: Equatable, Identifiable {
    let hour: Int
    let totalTokens: Int
    var id: Int { hour }
}

struct QwenCodeUsageResult: Equatable {
    let days: [QwenCodeDayUsage]
    let models: [QwenCodeModelUsage]
    let todayHours: [QwenCodeHourUsage]
    // 日期 → 模型 → 互斥五类 Token，落盘为按天模型明细
    var dayModels: [String: [String: ModelTokenTally]] = [:]

    var today: QwenCodeDayUsage? { days.last }
    var weekTotal: Int { days.reduce(0) { qwenSaturatedAdd($0, $1.totalTokens) } }
    var weekMessages: Int { days.reduce(0) { qwenSaturatedAdd($0, $1.messageCount) } }
    var weekSessions: Int { days.reduce(0) { qwenSaturatedAdd($0, $1.sessionCount) } }
    // 日期 → 会话数，供按天落盘
    var daySessions: [String: Int] {
        days.reduce(into: [:]) { result, day in
            if day.sessionCount > 0 { result[day.date] = day.sessionCount }
        }
    }
}

enum QwenCodeUsageError: LocalizedError, Equatable {
    case dataUnavailable
    case scanFailed
    case invalidSummary
    case summaryTooLarge

    static let missingSummaryHint = "若使用 Qwen Code 0.x，请结束终端会话后刷新。"

    var errorDescription: String? {
        switch self {
        case .dataUnavailable:
            return "未找到 Qwen Code 本地用量记录"
        case .scanFailed:
            return "Qwen Code 本地用量读取失败"
        case .invalidSummary:
            return "Qwen Code 找不到可识别的用量摘要记录"
        case .summaryTooLarge:
            return "Qwen Code 用量摘要超过 64 MiB，无法完整读取"
        }
    }
}

enum QwenCodeUsage {
    static var usageRecordURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".qwen/usage_record.jsonl")
    }

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: usageRecordURL.path)
    }

    private struct SessionRecord: Decodable {
        struct ModelRecord: Decodable {
            let requests: Int?
            let inputTokens: Int?
            let outputTokens: Int?
            let cachedTokens: Int?
            let thoughtsTokens: Int?
        }

        let version: Int?
        let sessionId: String?
        let timestamp: Double?
        let project: String?
        let runScoped: Bool?
        let startTime: Double?
        let transcriptRebuild: Bool?
        let requestExecutionIds: [String]?
        let models: [String: ModelRecord]

        var key: SessionKey? {
            guard let id = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            return SessionKey(id: id, project: project ?? "")
        }

        var window: Range<Double>? {
            guard let startTime, let timestamp, startTime.isFinite, startTime >= 0,
                  startTime <= timestamp else { return nil }
            return startTime..<timestamp
        }

        var requestIDs: Set<String>? {
            guard let requestExecutionIds, !requestExecutionIds.isEmpty,
                  requestExecutionIds.allSatisfy({ !$0.isEmpty }) else { return nil }
            let unique = Set(requestExecutionIds)
            let requests = models.values.reduce(0) {
                qwenSaturatedAdd($0, max($1.requests ?? 0, 0))
            }
            return unique.count == requestExecutionIds.count && unique.count == requests ? unique : nil
        }

        func coversModels(of other: SessionRecord) -> Bool {
            other.models.allSatisfy { name, rhs in
                guard let lhs = models[name] else { return false }
                return max(lhs.requests ?? 0, 0) >= max(rhs.requests ?? 0, 0)
                    && max(lhs.inputTokens ?? 0, 0) >= max(rhs.inputTokens ?? 0, 0)
                    && max(lhs.cachedTokens ?? 0, 0) >= max(rhs.cachedTokens ?? 0, 0)
                    && max(lhs.outputTokens ?? 0, 0) >= max(rhs.outputTokens ?? 0, 0)
                    && max(lhs.thoughtsTokens ?? 0, 0) >= max(rhs.thoughtsTokens ?? 0, 0)
            }
        }
    }

    private struct SessionKey: Hashable {
        let id: String
        let project: String
    }

    private struct Run {
        let record: SessionRecord
        let window: Range<Double>
        let ids: Set<String>?

        func overlaps(_ other: Run) -> Bool {
            window == other.window
                || (window.lowerBound < other.window.upperBound && other.window.lowerBound < window.upperBound)
        }
    }

    private struct SessionSummaries {
        var snapshot: SessionRecord?
        var runs: [Run] = []
        private var latestEnd = -Double.infinity

        mutating func append(_ record: SessionRecord) {
            guard record.runScoped == true, let window = record.window else {
                snapshot = record
                return
            }
            let run = Run(record: record, window: window, ids: record.requestIDs)
            if window.lowerBound < latestEnd || (window.isEmpty && window.lowerBound == latestEnd) {
                var duplicates: [Int] = []
                for index in runs.indices.reversed() {
                    let prior = runs[index]
                    guard prior.overlaps(run) else { continue }
                    if let oldIDs = prior.ids, let newIDs = run.ids {
                        if oldIDs.isDisjoint(with: newIDs) { continue }
                        if oldIDs.isStrictSuperset(of: newIDs), prior.record.coversModels(of: record) {
                            return
                        }
                    }
                    duplicates.append(index)
                }
                for index in duplicates { runs.remove(at: index) }
            }
            runs.append(run)
            latestEnd = max(latestEnd, window.upperBound)
        }

        var selected: [SessionRecord] {
            guard !runs.isEmpty else { return snapshot.map { [$0] } ?? [] }
            var records = runs.map(\.record)
            // Snapshots can repeat run totals. Add one only when its usage is demonstrably separate.
            if let snapshot, let window = snapshot.window {
                let candidate = Run(record: snapshot, window: window, ids: snapshot.requestIDs)
                if runs.allSatisfy({ run in
                    if let ids = candidate.ids, let runIDs = run.ids { return ids.isDisjoint(with: runIDs) }
                    return snapshot.transcriptRebuild == true && !candidate.overlaps(run)
                }) {
                    records.append(snapshot)
                }
            }
            return records
        }
    }

    private static let chunkSize = 1 * 1024 * 1024
    private static let maximumLineBytes = 4 * 1024 * 1024
    private static let maximumScanBytes: UInt64 = 64 * 1024 * 1024

    static func load(
        usageRecordURL: URL = usageRecordURL,
        now: Date = Date(),
        windowDays: Int = 7,
        calendar: Calendar = .current
    ) throws -> QwenCodeUsageResult {
        do {
            return try loadSnapshot(usageRecordURL: usageRecordURL, now: now,
                                    windowDays: windowDays, calendar: calendar)
        } catch let error as QwenCodeUsageError {
            throw error
        } catch {
            throw QwenCodeUsageError.scanFailed
        }
    }

    private static func loadSnapshot(
        usageRecordURL: URL, now: Date, windowDays: Int, calendar: Calendar
    ) throws -> QwenCodeUsageResult {
        guard FileManager.default.fileExists(atPath: usageRecordURL.path) else {
            throw QwenCodeUsageError.dataUnavailable
        }

        let records = try scan(usageRecordURL)
        let span = max(windowDays, 1)
        let oldestDate = calendar.date(byAdding: .day, value: 1 - span, to: now) ?? now
        let oldestDay = calendar.startOfDay(for: oldestDate)
        let todayKey = localDayKey(now, calendar: calendar)
        var days: [String: QwenCodeDayUsage] = [:]
        var models: [String: QwenCodeModelUsage] = [:]
        var dayModels: [String: [String: ModelTokenTally]] = [:]
        var sessionsByDay: [String: Set<SessionKey>] = [:]
        var todayHours: [Int: Int] = [:]

        let selected = records.lazy.flatMap { key, summaries in
            summaries.selected.map { (key, $0) }
        }
        for (key, record) in selected {
            guard let milliseconds = record.timestamp else { continue }

            let date = Date(timeIntervalSince1970: milliseconds / 1_000)
            guard date >= oldestDay, date <= now else { continue }
            let dayKey = localDayKey(date, calendar: calendar)
            var day = days[dayKey] ?? QwenCodeDayUsage(date: dayKey)

            for (rawName, rawModel) in record.models {
                let modelName = normalizedModel(rawName)
                let prompt = nonNegative(rawModel.inputTokens)
                let cached = min(nonNegative(rawModel.cachedTokens), prompt)
                let input = prompt - cached
                let output = nonNegative(rawModel.outputTokens)
                let reasoning = nonNegative(rawModel.thoughtsTokens)
                let requests = nonNegative(rawModel.requests)
                let total = qwenSaturatedSum(input, cached, output, reasoning)

                day.inputTokens = qwenSaturatedAdd(day.inputTokens, input)
                day.cachedInputTokens = qwenSaturatedAdd(day.cachedInputTokens, cached)
                day.outputTokens = qwenSaturatedAdd(day.outputTokens, output)
                day.reasoningTokens = qwenSaturatedAdd(day.reasoningTokens, reasoning)
                day.messageCount = qwenSaturatedAdd(day.messageCount, requests)

                var model = models[modelName] ?? QwenCodeModelUsage(model: modelName)
                model.inputTokens = qwenSaturatedAdd(model.inputTokens, input)
                model.cachedInputTokens = qwenSaturatedAdd(model.cachedInputTokens, cached)
                model.outputTokens = qwenSaturatedAdd(model.outputTokens, output)
                model.reasoningTokens = qwenSaturatedAdd(model.reasoningTokens, reasoning)
                model.messageCount = qwenSaturatedAdd(model.messageCount, requests)
                models[modelName] = model
                dayModels[dayKey, default: [:]][modelName, default: .init()] += ModelTokenTally(
                    input: input, cached: cached, output: output, reasoning: reasoning)

                if dayKey == todayKey {
                    let hour = calendar.component(.hour, from: date)
                    todayHours[hour] = qwenSaturatedAdd(todayHours[hour] ?? 0, total)
                }
            }

            days[dayKey] = day
            sessionsByDay[dayKey, default: []].insert(key)
        }

        let dayRows = (0..<span).map { index -> QwenCodeDayUsage in
            let date = calendar.date(byAdding: .day, value: index + 1 - span, to: now) ?? now
            let key = localDayKey(date, calendar: calendar)
            var day = days[key] ?? QwenCodeDayUsage(date: key)
            day.sessionCount = sessionsByDay[key]?.count ?? 0
            return day
        }
        let modelRows = models.values.filter { $0.totalTokens > 0 }.sorted {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending
        }
        let hourRows = (0..<24).map {
            QwenCodeHourUsage(hour: $0, totalTokens: todayHours[$0] ?? 0)
        }
        return QwenCodeUsageResult(days: dayRows, models: modelRows, todayHours: hourRows,
                                   dayModels: dayModels.compactMapValues(ModelTokenTally.nonEmpty))
    }

    private static func scan(_ file: URL) throws -> [SessionKey: SessionSummaries] {
        let resolvedFile = file.resolvingSymlinksInPath()
        let values = try resolvedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw QwenCodeUsageError.scanFailed
        }
        // An incomplete scan cannot authorize a replacement of saved history.
        guard UInt64(max(values.fileSize ?? 0, 0)) <= maximumScanBytes else {
            throw QwenCodeUsageError.summaryTooLarge
        }
        let handle = try FileHandle(forReadingFrom: resolvedFile)
        defer { try? handle.close() }

        let decoder = JSONDecoder()
        let newline = UInt8(ascii: "\n")
        var carry = Data()
        var records: [SessionKey: SessionSummaries] = [:]
        var droppingOversizedLine = false
        var hasUnusableRecord = false
        var reachedEnd = false
        var bytesRemaining = maximumScanBytes

        func consume(_ data: Data) {
            guard data.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return }
            guard data.count <= maximumLineBytes,
                  let record = try? decoder.decode(SessionRecord.self, from: data),
                  record.version == 1,
                  let milliseconds = record.timestamp,
                  milliseconds.isFinite,
                  milliseconds > 0,
                  let key = record.key,
                  record.runScoped != true || record.window != nil
            else {
                hasUnusableRecord = true
                return
            }
            records[key, default: SessionSummaries()].append(record)
        }

        while !reachedEnd {
            let chunk = try handle.read(upToCount: min(chunkSize, Int(bytesRemaining) + 1)) ?? Data()
            guard UInt64(chunk.count) <= bytesRemaining else { throw QwenCodeUsageError.summaryTooLarge }
            bytesRemaining -= UInt64(chunk.count)
            var data: Data
            if chunk.isEmpty {
                guard !carry.isEmpty else { break }
                data = carry
                data.append(newline)
                carry.removeAll(keepingCapacity: false)
                reachedEnd = true
            } else if carry.isEmpty {
                data = chunk
            } else {
                data = carry + chunk
                carry.removeAll(keepingCapacity: false)
            }

            var lineStart = data.startIndex
            while lineStart < data.endIndex {
                guard let end = data[lineStart...].firstIndex(of: newline) else {
                    let remainder = data[lineStart...]
                    if droppingOversizedLine || remainder.count > maximumLineBytes {
                        droppingOversizedLine = droppingOversizedLine || remainder.count > maximumLineBytes
                        if droppingOversizedLine { hasUnusableRecord = true }
                        carry.removeAll(keepingCapacity: false)
                    } else {
                        carry = Data(remainder)
                    }
                    break
                }

                if droppingOversizedLine {
                    droppingOversizedLine = false
                } else {
                    consume(Data(data[lineStart..<end]))
                }
                lineStart = data.index(after: end)
            }
        }
        if records.isEmpty && hasUnusableRecord { throw QwenCodeUsageError.invalidSummary }
        return records
    }

    private static func normalizedModel(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "unknown" : value
    }

    private static func nonNegative(_ value: Int?) -> Int { max(value ?? 0, 0) }

    private static func localDayKey(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }
}

private func qwenSaturatedAdd(_ lhs: Int, _ rhs: Int) -> Int {
    let (value, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? Int.max : value
}

private func qwenSaturatedSum(_ values: Int...) -> Int {
    values.reduce(0, qwenSaturatedAdd)
}
