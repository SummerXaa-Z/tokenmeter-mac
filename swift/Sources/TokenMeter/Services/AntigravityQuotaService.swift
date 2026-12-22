import Foundation
import Darwin

// Google Antigravity 订阅额度只通过用户本机已安装并登录的官方 agy CLI
// (`agy usage --json`) 查询。TokenMeter 不读取任何 Antigravity 凭据文件，
// 不探测未公开本机端口，也不保存原始命令输出或账户身份信息。

enum AntigravityQuotaError: LocalizedError, Equatable {
    case cliNotFound
    case notLoggedIn
    case unsupportedAccount
    case launchFailed
    case timedOut
    case outputTooLarge
    case pipeReadFailed
    case commandFailed(code: Int32)
    case decodeFailed

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "未找到 agy CLI。安装并登录 Antigravity CLI 后可查看订阅额度。"
        case .notLoggedIn:
            return "agy CLI 尚未登录。请先在终端运行 agy login 后重试。"
        case .unsupportedAccount:
            return "当前 agy 账户不支持配额查询（如使用自备 Gemini API Key）。"
        case .launchFailed:
            return "agy CLI 无法启动。请检查本机安装后重试。"
        case .timedOut:
            return "Antigravity 订阅额度查询超时，请稍后重试。"
        case .outputTooLarge:
            return "agy CLI 返回的数据超出安全上限，已停止读取。"
        case .pipeReadFailed:
            return "agy CLI 输出读取失败，请稍后重试。"
        case .commandFailed(let code):
            return "agy usage 查询失败（退出码 \(code)）。"
        case .decodeFailed:
            return "agy usage 返回了无法识别的额度数据，请更新 agy CLI 后重试。"
        }
    }

    var isTransient: Bool {
        switch self {
        case .launchFailed, .timedOut, .pipeReadFailed:
            return true
        default:
            return false
        }
    }
}

struct AntigravityQuotaBucket: Decodable, Equatable, Identifiable {
    let id: String
    let name: String?
    let window: String?
    let remainingFraction: Double?
    let resetTime: String?

    var remainingPercent: Double? {
        guard let remainingFraction, remainingFraction.isFinite else { return nil }
        return min(max(remainingFraction * 100, 0), 100)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, window
        case remainingFraction = "remaining_fraction"
        case resetTime = "reset_time"
    }

    init(
        id: String,
        name: String? = nil,
        window: String? = nil,
        remainingFraction: Double? = nil,
        resetTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedWindow = try container.decodeIfPresent(String.self, forKey: .window)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        name = decodedName?.isEmpty == false ? decodedName : nil
        window = decodedWindow?.isEmpty == false ? decodedWindow : nil
        id = (decodedID?.isEmpty == false ? decodedID : nil)
            ?? window
            ?? name
            ?? "bucket"
        remainingFraction = try container.decodeIfPresent(Double.self, forKey: .remainingFraction)
        let decodedReset = try container.decodeIfPresent(String.self, forKey: .resetTime)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        resetTime = decodedReset?.isEmpty == false ? decodedReset : nil
    }
}

struct AntigravityQuotaGroup: Decodable, Equatable, Identifiable {
    let name: String
    let description: String?
    let buckets: [AntigravityQuotaBucket]

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description, buckets
    }

    init(name: String, description: String? = nil, buckets: [AntigravityQuotaBucket]) {
        self.name = name
        self.description = description
        self.buckets = buckets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try container.decodeIfPresent(String.self, forKey: .name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        name = rawName?.isEmpty == false ? rawName! : "Antigravity"
        let rawDesc = try container.decodeIfPresent(String.self, forKey: .description)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        description = rawDesc?.isEmpty == false ? rawDesc : nil
        buckets = try container.decodeIfPresent([AntigravityQuotaBucket].self, forKey: .buckets) ?? []
    }
}

struct AntigravityQuotaSnapshot: Equatable {
    let description: String?
    let groups: [AntigravityQuotaGroup]
    let fetchedAt: Date

    var hasBuckets: Bool {
        groups.contains { !$0.buckets.isEmpty }
    }
}

protocol AntigravityQuotaCommandRunning: Sendable {
    func run(arguments: [String], timeout: TimeInterval) async throws -> Data
}

enum AntigravityQuotaService {
    static let commandTimeout: TimeInterval = 15
    static let usageArguments = ["usage", "--json"]

    private struct Envelope: Decodable {
        let status: String?
        let response: String?
        let error: String?
        let command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let description: String?
        let groups: [AntigravityQuotaGroup]?
    }

    static func load(
        runner: any AntigravityQuotaCommandRunning = AntigravityCLIProcessRunner(),
        now: @escaping () -> Date = Date.init
    ) async throws -> AntigravityQuotaSnapshot {
        let data = try await runner.run(arguments: usageArguments, timeout: commandTimeout)
        return try parseSnapshot(data, fetchedAt: now())
    }

    static func parseSnapshot(_ data: Data, fetchedAt: Date = Date()) throws -> AntigravityQuotaSnapshot {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw AntigravityQuotaError.decodeFailed
        }

        let status = envelope.status?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let diagnostic = [envelope.error, envelope.response]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        if let status, status != "SUCCESS" {
            if let mapped = classifyFailureText(diagnostic) { throw mapped }
            throw AntigravityQuotaError.decodeFailed
        }

        guard let usageData = envelope.command?.data else {
            if let mapped = classifyFailureText(diagnostic) { throw mapped }
            throw AntigravityQuotaError.decodeFailed
        }

        let groups = usageData.groups ?? []
        let trimmedDesc = usageData.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = trimmedDesc?.isEmpty == false ? trimmedDesc : nil
        return AntigravityQuotaSnapshot(
            description: desc,
            groups: groups,
            fetchedAt: fetchedAt
        )
    }

    private static func classifyFailureText(_ lowered: String) -> AntigravityQuotaError? {
        if lowered.contains("api key") || lowered.contains("byok") || lowered.contains("gemini_api_key") {
            return .unsupportedAccount
        }
        if lowered.contains("not logged in")
            || lowered.contains("sign in")
            || lowered.contains("agy login")
            || lowered.contains("unauthenticated")
            || lowered.contains("authenticate")
        {
            return .notLoggedIn
        }
        return nil
    }
}

struct AntigravityCLIProcessRunner: AntigravityQuotaCommandRunning {
    static let maximumStdoutBytes = 1_048_576
    static let maximumStderrBytes = 262_144

    func run(arguments: [String], timeout: TimeInterval) async throws -> Data {
        guard let executable = Self.resolveExecutable() else {
            throw AntigravityQuotaError.cliNotFound
        }
        let environment = Self.sanitizedEnvironment()
        return try await Task.detached(priority: .utility) {
            try Self.runBlocking(
                executable: executable,
                arguments: arguments,
                environment: environment,
                timeout: timeout,
                maximumStdoutBytes: Self.maximumStdoutBytes,
                maximumStderrBytes: Self.maximumStderrBytes
            )
        }.value
    }

    static func runBlocking(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        maximumStdoutBytes: Int,
        maximumStderrBytes: Int
    ) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let stdoutCapture = BoundedPipeReader(limit: maximumStdoutBytes)
        let stderrCapture = BoundedPipeReader(limit: maximumStderrBytes)
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            throw AntigravityQuotaError.launchFailed
        }

        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutCapture.drain(stdout.fileHandleForReading)
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrCapture.drain(stderr.fileHandleForReading)
            readers.leave()
        }

        let deadline = DispatchTime.now() + max(timeout, 0)
        if finished.wait(timeout: deadline) == .timedOut {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1)
            }
            _ = Self.finishReaders(readers, stdout: stdout, stderr: stderr)
            throw AntigravityQuotaError.timedOut
        }

        guard Self.finishReaders(readers, stdout: stdout, stderr: stderr) else {
            throw AntigravityQuotaError.pipeReadFailed
        }
        guard !stdoutCapture.exceededLimit, !stderrCapture.exceededLimit else {
            throw AntigravityQuotaError.outputTooLarge
        }
        guard !stdoutCapture.readFailed, !stderrCapture.readFailed else {
            throw AntigravityQuotaError.pipeReadFailed
        }
        guard process.terminationStatus == 0 else {
            // 不把 stderr 原文暴露到 UI 或日志，只做有限关键词分类与退出码回报。
            let stderrText = String(data: stderrCapture.data, encoding: .utf8)?.lowercased() ?? ""
            if stderrText.contains("api key") || stderrText.contains("byok") {
                throw AntigravityQuotaError.unsupportedAccount
            }
            if stderrText.contains("not logged in") || stderrText.contains("agy login") || stderrText.contains("sign in") {
                throw AntigravityQuotaError.notLoggedIn
            }
            throw AntigravityQuotaError.commandFailed(code: process.terminationStatus)
        }
        return stdoutCapture.data
    }

    private static func finishReaders(
        _ readers: DispatchGroup,
        stdout: Pipe,
        stderr: Pipe
    ) -> Bool {
        if readers.wait(timeout: .now() + 2) == .success { return true }
        try? stdout.fileHandleForReading.close()
        try? stderr.fileHandleForReading.close()
        return readers.wait(timeout: .now() + 1) == .success
    }

    static func executableSearchPath(home: URL) -> String {
        [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".gemini/antigravity/bin").path,
            home.appendingPathComponent(".homebrew/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ].joined(separator: ":")
    }

    static func sanitizedEnvironment(
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        // 不把 GEMINI_API_KEY 等凭据环境变量透传给子进程；agy 使用自己的本机登录态。
        let allowed = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "XDG_CONFIG_HOME",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
            "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
        ]
        var environment: [String: String] = [:]
        for key in allowed {
            if let value = processEnvironment[key] { environment[key] = value }
        }
        environment["HOME"] = home.path
        environment["PATH"] = executableSearchPath(home: home)
        return environment
    }

    static func resolveExecutable(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        for component in executableSearchPath(home: home).split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(component))
                .appendingPathComponent("agy")
            if fileManager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

private final class BoundedPipeReader: @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var storage = Data()
    private var didExceedLimit = false
    private var didFailRead = false

    init(limit: Int) {
        self.limit = max(limit, 0)
    }

    func drain(_ handle: FileHandle) {
        while true {
            do {
                guard let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty else {
                    return
                }
                append(chunk)
            } catch {
                lock.lock()
                didFailRead = true
                lock.unlock()
                return
            }
        }
    }

    private func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(limit - storage.count, 0)
        if chunk.count > remaining { didExceedLimit = true }
        if remaining > 0 {
            storage.append(contentsOf: chunk.prefix(remaining))
        }
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var exceededLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didExceedLimit
    }

    var readFailed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didFailRead
    }
}
