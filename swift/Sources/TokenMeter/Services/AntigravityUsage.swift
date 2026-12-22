import Foundation

// Google Antigravity 用量采集：纯本地只读扫描 Antigravity App
// (~/.gemini/antigravity/brain) 与 Antigravity CLI (~/.gemini/antigravity-cli/brain)
// 下的 <conversation-id>/.system_generated/logs/transcript.jsonl。
// 只解码 step_index/type/status/created_at/model/input_tokens/output_tokens/cache_read_tokens
// 白名单字段，不把对话正文、thinking、tool_calls 或错误信息载入结果。

struct AntigravityDayUsage: Equatable, Identifiable {
    let date: String
    var inputTokens = 0
    var cachedInputTokens = 0
    var outputTokens = 0
    var messageCount = 0
    var sessionCount = 0

    var id: String { date }
    var totalTokens: Int { inputTokens + cachedInputTokens + outputTokens }
    var cacheHitRate: Double? {
        let prompt = inputTokens + cachedInputTokens
        guard prompt > 0 else { return nil }
        return Double(cachedInputTokens) / Double(prompt) * 100
    }
}

struct AntigravityModelUsage: Equatable, Identifiable {
    let model: String
    var inputTokens = 0
    var cachedInputTokens = 0
    var outputTokens = 0
    var messageCount = 0

    var id: String { model }
    var totalTokens: Int { inputTokens + cachedInputTokens + outputTokens }
}

struct AntigravityHourUsage: Equatable, Identifiable {
    let hour: Int
    let totalTokens: Int
    var id: Int { hour }
}

struct AntigravityUsageResult: Equatable {
    let days: [AntigravityDayUsage]
    let models: [AntigravityModelUsage]
    let todayHours: [AntigravityHourUsage]
    // 日期 → 模型 → 互斥五类 Token，落盘为按天模型明细
    var dayModels: [String: [String: ModelTokenTally]] = [:]
    // 窗口内最近有界逐轮明细（纯内存，不落盘）
    var recentEvents: [LocalUsageActivityItem] = []
    // 截断前的窗口内非零记录总条数
    var recentEventsTotalCount: Int = 0

    var today: AntigravityDayUsage? { days.last }
    var weekTotal: Int { days.reduce(0) { $0 + $1.totalTokens } }
    var weekMessages: Int { days.reduce(0) { $0 + $1.messageCount } }
    var weekSessions: Int { days.reduce(0) { $0 + $1.sessionCount } }
    var daySessions: [String: Int] {
        days.reduce(into: [:]) { result, day in
            if day.sessionCount > 0 { result[day.date] = day.sessionCount }
        }
    }
}

enum AntigravityUsageError: LocalizedError, Equatable {
    case dataUnavailable
    case scanFailed

    var errorDescription: String? {
        switch self {
        case .dataUnavailable: return "未找到 Antigravity 本地会话日志"
        case .scanFailed: return "Antigravity 本地用量读取失败"
        }
    }
}

enum AntigravityUsage {
    static var appBrainRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain")
    }

    static var cliBrainRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/brain")
    }

    static var defaultRoots: [URL] { [appBrainRoot, cliBrainRoot] }

    static var isAvailable: Bool {
        defaultRoots.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    private struct TranscriptLine: Decodable {
        let stepIndex: Int?
        let type: String?
        let status: String?
        let createdAt: String?
        let model: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadTokens: Int?

        enum CodingKeys: String, CodingKey {
            case stepIndex = "step_index"
            case type
            case status
            case createdAt = "created_at"
            case model
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadTokens = "cache_read_tokens"
        }
    }

    private struct StepUsage: Equatable {
        let dedupKey: String
        let conversationID: String
        let timestamp: Date
        let model: String
        let inputTokens: Int
        let cachedTokens: Int
        let outputTokens: Int
    }

    private struct FileSummary {
        let size: UInt64
        let mtime: Date
        let conversationID: String
        let steps: [String: StepUsage]
    }

    private static var cache: [String: FileSummary] = [:]
    private static let cacheLock = NSLock()

    static func load(
        roots: [URL] = defaultRoots,
        now: Date = Date(),
        windowDays: Int = 7,
        calendar: Calendar = .current
    ) throws -> AntigravityUsageResult {
        do {
            return try loadSnapshot(
                roots: roots,
                now: now,
                windowDays: windowDays,
                calendar: calendar
            )
        } catch let error as AntigravityUsageError {
            throw error
        } catch {
            throw AntigravityUsageError.scanFailed
        }
    }

    static func load(
        brainRoot: URL,
        now: Date = Date(),
        windowDays: Int = 7,
        calendar: Calendar = .current
    ) throws -> AntigravityUsageResult {
        try load(roots: [brainRoot], now: now, windowDays: windowDays, calendar: calendar)
    }

    private static func loadSnapshot(
        roots: [URL], now: Date, windowDays: Int, calendar: Calendar
    ) throws -> AntigravityUsageResult {
        let existingRoots = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existingRoots.isEmpty else {
            throw AntigravityUsageError.dataUnavailable
        }

        let span = max(windowDays, 1)
        let oldestDate = calendar.date(byAdding: .day, value: 1 - span, to: now) ?? now
        let oldestDay = calendar.startOfDay(for: oldestDate)

        var files: [(conversationID: String, url: URL)] = []
        for root in existingRoots {
            files.append(contentsOf: try transcriptFiles(in: root, modifiedSince: oldestDay))
        }

        // 若同一 conversation_id + step_index 同时出现在 App 与 CLI 目录，以较新 mtime 为准，
        // 避免跨目录重复计数。
        var dedupedSteps: [String: (mtime: Date, step: StepUsage)] = [:]
        for entry in files {
            let summary = try cachedSummary(entry.url, conversationID: entry.conversationID)
            for (key, step) in summary.steps {
                if let current = dedupedSteps[key] {
                    if summary.mtime >= current.mtime {
                        dedupedSteps[key] = (summary.mtime, step)
                    }
                } else {
                    dedupedSteps[key] = (summary.mtime, step)
                }
            }
        }

        var days: [String: AntigravityDayUsage] = [:]
        var models: [String: AntigravityModelUsage] = [:]
        var dayModels: [String: [String: ModelTokenTally]] = [:]
        var sessionsByDay: [String: Set<String>] = [:]
        var todayHours: [Int: Int] = [:]
        var rawEvents: [LocalUsageActivityItem] = []
        let todayKey = localDayKey(now, calendar: calendar)

        for (_, record) in dedupedSteps {
            let step = record.step
            guard step.timestamp >= oldestDay, step.timestamp <= now else { continue }
            let dayKey = localDayKey(step.timestamp, calendar: calendar)

            var day = days[dayKey] ?? AntigravityDayUsage(date: dayKey)
            day.inputTokens += step.inputTokens
            day.cachedInputTokens += step.cachedTokens
            day.outputTokens += step.outputTokens
            day.messageCount += 1
            days[dayKey] = day
            sessionsByDay[dayKey, default: []].insert(step.conversationID)

            if dayKey == todayKey {
                let hour = calendar.component(.hour, from: step.timestamp)
                todayHours[hour, default: 0] += step.inputTokens + step.cachedTokens + step.outputTokens
            }

            var model = models[step.model] ?? AntigravityModelUsage(model: step.model)
            model.inputTokens += step.inputTokens
            model.cachedInputTokens += step.cachedTokens
            model.outputTokens += step.outputTokens
            model.messageCount += 1
            models[step.model] = model

            let tally = ModelTokenTally(
                input: step.inputTokens,
                cached: step.cachedTokens,
                output: step.outputTokens
            )
            dayModels[dayKey, default: [:]][step.model, default: .init()] += tally
            if !tally.isEmpty {
                rawEvents.append(LocalUsageActivityItem(
                    id: "",
                    source: .antigravity,
                    granularity: .request,
                    timestamp: step.timestamp,
                    usageDate: dayKey,
                    model: step.model,
                    upstreamProvider: nil,
                    tally: tally,
                    nativeEstimatedCostUSD: nil
                ))
            }
        }

        let dayRows = (0..<span).map { index -> AntigravityDayUsage in
            let date = calendar.date(byAdding: .day, value: index + 1 - span, to: now) ?? now
            let key = localDayKey(date, calendar: calendar)
            var day = days[key] ?? AntigravityDayUsage(date: key)
            day.sessionCount = sessionsByDay[key]?.count ?? 0
            return day
        }
        let modelRows = models.values.filter { $0.totalTokens > 0 }.sorted {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending
        }
        let hourRows = (0..<24).map {
            AntigravityHourUsage(hour: $0, totalTokens: todayHours[$0] ?? 0)
        }
        let activity = LocalUsageActivity.boundedBatch(rawEvents)
        return AntigravityUsageResult(
            days: dayRows,
            models: modelRows,
            todayHours: hourRows,
            dayModels: dayModels.compactMapValues(ModelTokenTally.nonEmpty),
            recentEvents: activity.items,
            recentEventsTotalCount: activity.totalCount
        )
    }

    // 只检查 <brain>/<conversation-id>/.system_generated/logs/transcript.jsonl，
    // 不递归 scratch/artifacts，也不跟随符号链接。
    private static func transcriptFiles(
        in root: URL, modifiedSince cutoff: Date
    ) throws -> [(conversationID: String, url: URL)] {
        let fileManager = FileManager.default
        guard fileManager.isReadableFile(atPath: root.path),
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw AntigravityUsageError.scanFailed }

        let children = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        var result: [(String, URL)] = []
        for dir in children {
            let dirValues = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard dirValues.isSymbolicLink != true, dirValues.isDirectory == true else { continue }
            let transcript = dir
                .appendingPathComponent(".system_generated", isDirectory: true)
                .appendingPathComponent("logs", isDirectory: true)
                .appendingPathComponent("transcript.jsonl", isDirectory: false)
            guard fileManager.fileExists(atPath: transcript.path) else { continue }
            let values = try transcript.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ])
            guard values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  (values.contentModificationDate ?? .distantPast) >= cutoff
            else { continue }
            result.append((dir.lastPathComponent, transcript))
        }
        return result
    }

    private static func cachedSummary(_ file: URL, conversationID: String) throws -> FileSummary {
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            throw AntigravityUsageError.scanFailed
        }
        let attrs = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = UInt64(max(attrs.fileSize ?? 0, 0))
        let mtime = attrs.contentModificationDate ?? .distantPast

        cacheLock.lock()
        let hit = cache[file.path]
        cacheLock.unlock()
        if let hit, hit.size == size, hit.mtime == mtime, hit.conversationID == conversationID {
            return hit
        }

        let summary = try scanJSONL(file, size: size, mtime: mtime, conversationID: conversationID)
        cacheLock.lock()
        cache[file.path] = summary
        cacheLock.unlock()
        return summary
    }

    private static func scanJSONL(
        _ file: URL, size: UInt64, mtime: Date, conversationID: String
    ) throws -> FileSummary {
        var steps: [String: StepUsage] = [:]
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        let decoder = JSONDecoder()
        let newline = UInt8(ascii: "\n")
        let chunkSize = 2 * 1024 * 1024
        var carry = Data()
        var reachedEnd = false
        var lineNumber = 0

        while !reachedEnd {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            var data: Data
            if chunk.isEmpty {
                guard !carry.isEmpty else { break }
                data = carry
                data.append(newline)
                carry = Data()
                reachedEnd = true
            } else if carry.isEmpty {
                data = chunk
            } else {
                data = carry + chunk
                carry = Data()
            }

            var lineStart = data.startIndex
            while lineStart < data.endIndex {
                guard let end = data[lineStart...].firstIndex(of: newline) else {
                    carry = data[lineStart...]
                    break
                }
                let lineData = data[lineStart..<end]
                lineStart = data.index(after: end)
                lineNumber += 1
                guard let line = try? decoder.decode(TranscriptLine.self, from: lineData) else {
                    continue
                }
                if let usage = stepUsage(
                    line,
                    conversationID: conversationID,
                    filePath: file.path,
                    lineNumber: lineNumber
                ) {
                    // 同会话同一 step_index 再次写入时后条覆盖前条，避免重复累加。
                    steps[usage.dedupKey] = usage
                }
            }
        }
        return FileSummary(size: size, mtime: mtime, conversationID: conversationID, steps: steps)
    }

    private static func stepUsage(
        _ line: TranscriptLine,
        conversationID: String,
        filePath: String,
        lineNumber: Int
    ) -> StepUsage? {
        if line.status?.uppercased() == "RUNNING" { return nil }
        let input = max(line.inputTokens ?? 0, 0)
        let cached = max(line.cacheReadTokens ?? 0, 0)
        let output = max(line.outputTokens ?? 0, 0)
        guard input + cached + output > 0 else { return nil }
        guard let createdAt = line.createdAt, let timestamp = parseDate(createdAt) else { return nil }

        let dedupKey: String
        if let stepIndex = line.stepIndex {
            dedupKey = "\(conversationID):step:\(stepIndex)"
        } else {
            dedupKey = "\(filePath)#\(lineNumber)"
        }
        return StepUsage(
            dedupKey: dedupKey,
            conversationID: conversationID,
            timestamp: timestamp,
            model: normalizedModel(line.model, type: line.type),
            inputTokens: input,
            cachedTokens: cached,
            outputTokens: output
        )
    }

    private static func normalizedModel(_ model: String?, type: String?) -> String {
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if type?.uppercased() == "CHECKPOINT" { return "compaction" }
        return "unknown"
    }

    private static func parseDate(_ value: String) -> Date? {
        if let date = fractionalISO8601.date(from: value) { return date }
        return standardISO8601.date(from: value)
    }

    private static let standardISO8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalISO8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func localDayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0
        )
    }
}
