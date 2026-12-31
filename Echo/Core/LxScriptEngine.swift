import Foundation
import Combine
import JavaScriptCore
import CryptoKit
import CommonCrypto

func lxMD5(_ input: String) -> String { digest("md5", input) }

private func digest(_ algorithm: String, _ input: String) -> String {
    let bytes = Data(input.utf8)
    let result: [UInt8]
    switch algorithm.lowercased() {
    case "sha1": result = Array(Insecure.SHA1.hash(data: bytes))
    case "sha256": result = Array(SHA256.hash(data: bytes))
    case "sha384": result = Array(SHA384.hash(data: bytes))
    case "sha512": result = Array(SHA512.hash(data: bytes))
    default: result = Array(Insecure.MD5.hash(data: bytes))
    }
    return result.map { String(format: "%02x", $0) }.joined()
}

private func encrypt(_ text: String, _ mode: String, _ key: String, _ iv: String) -> String {
    let keyBytes = Array(key.utf8), input = Array(text.utf8), vector = Array(iv.utf8)
    let ecb = mode.lowercased().hasSuffix("ecb")
    guard [16, 24, 32].contains(keyBytes.count),
          ecb || (mode.lowercased().hasSuffix("cbc") && vector.count == 16) else { return "" }
    let capacity = input.count + kCCBlockSizeAES128
    var output = [UInt8](repeating: 0, count: capacity)
    var count = 0
    let options = CCOptions(kCCOptionPKCS7Padding | (ecb ? kCCOptionECBMode : 0))
    let status: CCCryptorStatus = keyBytes.withUnsafeBytes { keyBuf in
        vector.withUnsafeBytes { ivBuf in
            input.withUnsafeBytes { inBuf in
                output.withUnsafeMutableBytes { outBuf in
                    guard let keyPtr = keyBuf.baseAddress, let outPtr = outBuf.baseAddress else {
                        return CCCryptorStatus(kCCParamError)
                    }
                    let ivPtr: UnsafeRawPointer? = ecb ? nil : ivBuf.baseAddress
                    if !ecb && ivPtr == nil { return CCCryptorStatus(kCCParamError) }
                    let inPtr: UnsafeRawPointer? = input.isEmpty ? nil : inBuf.baseAddress
                    return CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                        keyPtr, keyBytes.count, ivPtr, inPtr, input.count, outPtr, capacity, &count
                    )
                }
            }
        }
    }
    return status == kCCSuccess ? Data(output.prefix(count)).base64EncodedString() : ""
}

struct LxScript: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let text: String
    var enabled: Bool
    var sourceURL: String? = nil
    var pinned: Bool = false
    var isEnabled: Bool { enabled }
    var version: String? { metadata("version") }

    init(
        id: UUID,
        name: String,
        text: String,
        enabled: Bool,
        sourceURL: String? = nil,
        pinned: Bool = false
    ) {
        self.id = id
        self.name = name
        self.text = text
        self.enabled = enabled
        self.sourceURL = sourceURL
        self.pinned = pinned
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, text, enabled, sourceURL, pinned
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        text = try container.decode(String.self, forKey: .text)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

    func metadata(_ field: String) -> String {
        guard let range = text.range(of: "@" + field + #"[ \t]+[^\r\n*]+"#, options: .regularExpression) else { return "" }
        return text[range].dropFirst(field.count + 1).trimmingCharacters(in: .whitespaces)
    }
}

enum LxProbeSort {
    /// Orders scripts by probe results:
    /// - Returns `nil` when all probed sources failed (anti-miskill: preserve order & skip persist).
    /// - Preserves manual pinned scripts at the front in their manual relative order.
    /// - Sorts unpinned available scripts stably by ascending latency; failed/timeout/unprobed sink to bottom.
    /// - Never auto-disables any script.
    static func sortedScripts(
        _ scripts: [LxScript],
        results: [UUID: LxProbeResult]
    ) -> [LxScript]? {
        guard !scripts.isEmpty, !results.isEmpty else { return nil }
        guard scripts.contains(where: { results[$0.id]?.latency != nil }) else { return nil }

        let pinned = scripts.filter(\.pinned)
        let unpinned = scripts.filter { !$0.pinned }
        let availableUnpinned = unpinned
            .enumerated()
            .filter { results[$0.element.id]?.latency != nil }
            .sorted { lhs, rhs in
                let lms = results[lhs.element.id]?.latency ?? Int.max
                let rms = results[rhs.element.id]?.latency ?? Int.max
                if lms != rms { return lms < rms }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        let failedOrUnprobedUnpinned = unpinned.filter { results[$0.id]?.latency == nil }
        return pinned + availableUnpinned + failedOrUnprobedUnpinned
    }
}

/// Shared by the workers of this store, never persisted across launches.
actor LxDefaultDomainHealth {
    private var failures: [String: Int] = [:]

    func candidates(for source: LxDefaultSource) -> [URL] {
        let urls = source.candidateURLs
        let demoted = urls.filter { failures[$0.host ?? "", default: 0] >= 3 }
        return urls.filter { !demoted.contains($0) } + demoted
    }

    func record(host: String, success: Bool) {
        if success {
            failures[host] = 0
        } else {
            failures[host, default: 0] += 1
            if failures[host] == 3 {
                lxLog("默认音源 \(host) 连续失败 3 次，本次会话移至候选末尾")
            }
        }
    }
}

enum LxScriptBatchImporter {
    static let defaultMaxConcurrency = 5
    static let defaultPerLinkTimeout: TimeInterval = 15

    static let maxScriptBytes = 2 * 1024 * 1024
    typealias DefaultFetcher = @Sendable (URL) async throws -> (data: Data, status: Int, contentType: String?)

    private static let defaultSourceSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "User-Agent": "Echo/iOS",
            "Accept": "application/javascript, text/javascript, text/plain, */*"
        ]
        return URLSession(configuration: config)
    }()

    static let fetchDefault: DefaultFetcher = { url in
        let (data, response) = try await defaultSourceSession.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode, http.mimeType)
    }

    enum DefaultError: Error, Sendable {
        case http(Int)
        case network(Int)
        case invalid(String)

        var reason: String {
            switch self {
            case .http(let status): return "服务器返回 HTTP \(status)"
            case .network(let code):
                switch code {
                case URLError.notConnectedToInternet.rawValue: return "网络不可用（\(code)）"
                case URLError.timedOut.rawValue: return "连接超时（\(code)）"
                default: return "网络请求失败（\(code)）"
                }
            case .invalid(let reason): return reason
            }
        }
    }

    static func validateScriptText(_ text: String, contentType: String?) throws {
        guard text.utf8.count <= maxScriptBytes else { throw DefaultError.invalid("脚本超过 2 MB") }
        let mime = contentType?.lowercased() ?? ""
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard !body.isEmpty else { throw DefaultError.invalid("脚本为空") }
        guard !mime.contains("html"), !body.hasPrefix("<") else {
            throw DefaultError.invalid("返回了 HTML 页面")
        }
        let isJSONLiteral = (body.hasPrefix("[") || body.hasPrefix("\"")) &&
            (try? JSONSerialization.jsonObject(with: Data(body.utf8), options: .fragmentsAllowed)) != nil
        if mime.contains("json") || body.hasPrefix("{") || isJSONLiteral {
            throw DefaultError.invalid("返回了 JSON 数据")
        }
        // 兼容全局别名、IIFE 传参和野花、野草的转义属性名，仍要求 LX 初始化标记。
        let lx = #"(?:lx|\\u006[cC]\\u0078)"#
        let hasLX = body.range(of: #"(?<!\w)\#(lx)\s*[.\[]|(?:[=(]|\b(?:window|globalThis|self|global)\s*\.)\s*\#(lx)\b"#,
                               options: .regularExpression) != nil ||
            body.range(of: #"\[\s*(['"])(?:\#(lx)|\\x6[cC]\\x78)\1\s*\]"#, options: .regularExpression) != nil
        guard hasLX, body.contains("inited") || body.contains("EVENT_NAMES") else {
            throw DefaultError.invalid("脚本缺少 LX 初始化协议")
        }
    }

    static func fetchDefaultScriptWithFallback(
        source: LxDefaultSource,
        domainHealth: LxDefaultDomainHealth,
        fetcher: DefaultFetcher = fetchDefault
    ) async -> Result<(text: String, usedHost: String), DefaultError> {
        var firstError: DefaultError?
        for url in await domainHealth.candidates(for: source) {
            if Task.isCancelled { break }
            let host = url.host ?? ""
            let failure: DefaultError
            do {
                let response = try await fetcher(url)
                guard (200...299).contains(response.status) else { throw DefaultError.http(response.status) }
                guard response.data.count <= maxScriptBytes else { throw DefaultError.invalid("脚本超过 2 MB") }
                guard let text = String(data: response.data, encoding: .utf8) else {
                    throw DefaultError.invalid("脚本不是 UTF-8 编码")
                }
                try validateScriptText(text, contentType: response.contentType)
                await domainHealth.record(host: host, success: true)
                return .success((text, host))
            } catch let error as DefaultError {
                failure = error
            } catch {
                if Task.isCancelled { break }
                failure = .network((error as NSError).code)
            }
            if firstError == nil { firstError = failure }
            await domainHealth.record(host: host, success: false)
            lxLog("默认音源 \(source.slug) · \(host) 失败，\(failure.reason)")
        }
        return .failure(firstError ?? .network(URLError.cancelled.rawValue))
    }

    static func fetchScriptText(from url: URL, timeout: TimeInterval = defaultPerLinkTimeout) async throws -> String {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        return text
    }

    private struct IndexedOutput<Value: Sendable>: Sendable {
        let index: Int
        let value: Value
    }

    static func runBoundedConcurrent<Item: Sendable, Output: Sendable>(
        items: [Item],
        maxConcurrency: Int = defaultMaxConcurrency,
        operation: @escaping @Sendable (Item) async -> Output,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async -> [Output] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, items.count))
        var results = Array<Output?>(repeating: nil, count: items.count)
        await withTaskGroup(of: IndexedOutput<Output>.self) { group in
            for idx in 0..<limit {
                let item = items[idx]
                group.addTask { IndexedOutput(index: idx, value: await operation(item)) }
            }
            var nextIndex = limit
            var completed = 0
            for await entry in group {
                results[entry.index] = entry.value
                completed += 1
                if let onProgress {
                    await onProgress(completed, items.count)
                }
                if nextIndex < items.count {
                    let currentIndex = nextIndex
                    let item = items[currentIndex]
                    nextIndex += 1
                    group.addTask { IndexedOutput(index: currentIndex, value: await operation(item)) }
                }
            }
        }
        return results.compactMap { $0 }
    }
}

@MainActor
final class LxScriptStore: ObservableObject {
    static let shared = LxScriptStore()
    private static let key = "echo.lx.scripts.v1"
    private static let manualOffKey = "echo.lx.scripts.manualOff.v1"
    private static let migratedManualOffKey = "echo.lx.scripts.manualOff.migrated.v1"
    private static let catalogKey = "echo.lx.defaults.catalog.v1"
    private static let handledDefaultsKey = "echo.lx.defaults.handled.v1"
    private static let deletedDefaultsKey = "echo.lx.defaults.deleted.v1"
    private static let migratedDefaultsKey = "echo.lx.defaults.migrated.v2"

    enum SeedTrigger: String, Sendable {
        case startup, networkRecovered, foreground, manualRetry, restore
    }

    enum SeedState: Equatable {
        case idle
        case seeding(completed: Int, total: Int)
        case partialFailure(imported: Int, failed: Int, lastError: String)
        case failed(failed: Int, lastError: String)

        var isSeeding: Bool {
            if case .seeding = self { return true }
            return false
        }
    }

    @Published private(set) var scripts: [LxScript]
    @Published private(set) var defaultSeedState: SeedState = .idle
    private(set) var orderVersion: UInt64 = 0
    private(set) var persistCount: Int = 0
    private let userDefaults: UserDefaults
    private let fetcher: LxScriptBatchImporter.DefaultFetcher
    private let catalogFetcher: LxDefaultSources.CatalogFetcher
    private var catalog: [LxDefaultSource]
    private(set) var restoreNotice: String?
    private let domainHealth = LxDefaultDomainHealth()
    private var manualOff: Set<UUID>
    private var deletedDefaultSlugs: Set<String>
    private var skippedDefaultSlugs: Set<String> = []
    private struct Bootstrap {
        let trigger: SeedTrigger
        let task: Task<Void, Never>
        var deletedAtRequest: Set<String>
    }
    private var activeBootstrap: Bootstrap?
    private let now: () -> TimeInterval
    private var autoRetryCount = 0
    private var lastAutoAttempt: TimeInterval = 0
    private static let autoCooldowns: [TimeInterval] = [0, 15, 45]

    init(
        userDefaults: UserDefaults = .standard,
        catalogFetcher: @escaping LxDefaultSources.CatalogFetcher = LxDefaultSources.fetchCatalog,
        fetcher: @escaping LxScriptBatchImporter.DefaultFetcher = LxScriptBatchImporter.fetchDefault,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.userDefaults = userDefaults
        self.fetcher = fetcher
        self.catalogFetcher = catalogFetcher
        let cached = LxDefaultSources.catalog(slugs: userDefaults.stringArray(forKey: Self.catalogKey) ?? [])
        catalog = cached.isEmpty ? LxDefaultSources.fallback : cached
        self.now = now
        var loaded: [LxScript] = []
        var decodeFailed = false
        if let data = userDefaults.data(forKey: Self.key), !data.isEmpty {
            do {
                loaded = try JSONDecoder().decode([LxScript].self, from: data)
            } catch {
                // A legitimate [] means the user may have deliberately removed every source.
                decodeFailed = data.count > 2
                LogStore.shared.log("LX 音源解码失败（\(data.count) 字节），忽略旧 handled：\(decodeFailed)",
                                    level: .warning, category: "LX")
            }
        }
        scripts = loaded
        var deleted = Set(userDefaults.stringArray(forKey: Self.deletedDefaultsKey) ?? [])
        if !userDefaults.bool(forKey: Self.migratedDefaultsKey) {
            let legacy = Set(userDefaults.stringArray(forKey: Self.handledDefaultsKey) ?? [])
            deleted.formUnion(LxDefaultSources.migrateLegacyHandledURLs(
                legacy, existingScripts: loaded, storeDecodeFailed: decodeFailed
            ))
            userDefaults.set(deleted.sorted(), forKey: Self.deletedDefaultsKey)
            userDefaults.set(true, forKey: Self.migratedDefaultsKey)
            if !legacy.isEmpty {
                LogStore.shared.log("LX 默认音源迁移，旧记录 \(legacy.count)，保留删除记录 \(deleted.count)", category: "LX")
            }
        }
        deletedDefaultSlugs = deleted

        // Legacy disabled scripts may have been turned off deliberately. Never infer this again.
        if userDefaults.bool(forKey: Self.migratedManualOffKey) {
            let ids = userDefaults.stringArray(forKey: Self.manualOffKey) ?? []
            manualOff = Set(ids.compactMap(UUID.init(uuidString:)))
        } else {
            manualOff = Set(loaded.filter { !$0.enabled }.map(\.id))
            persistManualOff()
            userDefaults.set(true, forKey: Self.migratedManualOffKey)
        }
    }

    private func persistManualOff() {
        userDefaults.set(manualOff.map(\.uuidString).sorted(), forKey: Self.manualOffKey)
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(scripts)
            if data.count > 3 * 1024 * 1024 {
                LogStore.shared.log("LX 音源存储超过 3 MB（\(data.count) 字节）", level: .warning, category: "LX")
            }
            userDefaults.set(data, forKey: Self.key)
            persistCount += 1
        } catch {
            LogStore.shared.log("LX 音源编码失败，未能保存", level: .error, category: "LX")
        }
    }

    private func persistDeletedDefaults() {
        userDefaults.set(deletedDefaultSlugs.sorted(), forKey: Self.deletedDefaultsKey)
    }

    private func didImportScripts() {
        orderVersion &+= 1
        persist()
        let present = Set(scripts.compactMap { LxDefaultSources.slug(forURL: $0.sourceURL) })
        if !deletedDefaultSlugs.isDisjoint(with: present) {
            deletedDefaultSlugs.subtract(present)
            persistDeletedDefaults()
        }
        if !defaultSeedState.isSeeding && !hasPendingDefaultSources {
            defaultSeedState = .idle
        }
    }

    @discardableResult
    func importFromURL(_ url: URL, timeout: TimeInterval = LxScriptBatchImporter.defaultPerLinkTimeout) async throws -> LxScript {
        let text = try await LxScriptBatchImporter.fetchScriptText(from: url, timeout: timeout)
        return try importScript(text: text, name: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    private struct FetchedScript: Sendable {
        let name: String
        let text: String
        let sourceURL: String
    }

    func importFromURLs(
        _ urls: [URL],
        maxConcurrency: Int = LxScriptBatchImporter.defaultMaxConcurrency,
        perLinkTimeout: TimeInterval = LxScriptBatchImporter.defaultPerLinkTimeout,
        onProgress: (@MainActor @Sendable (Int, Int) -> Void)? = nil
    ) async -> (succeeded: Int, failed: Int) {
        guard !urls.isEmpty else { return (0, 0) }
        let fetched: [FetchedScript?] = await LxScriptBatchImporter.runBoundedConcurrent(
            items: urls,
            maxConcurrency: maxConcurrency,
            operation: { (url: URL) -> FetchedScript? in
                guard let text = try? await LxScriptBatchImporter.fetchScriptText(from: url, timeout: perLinkTimeout),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                return FetchedScript(name: url.lastPathComponent, text: text, sourceURL: url.absoluteString)
            },
            onProgress: { (completed: Int, total: Int) in
                if let onProgress {
                    await MainActor.run { onProgress(completed, total) }
                }
            }
        )
        var succeeded = 0
        for item in fetched {
            guard let item else { continue }
            let draft = LxScript(id: UUID(), name: item.name, text: item.text, enabled: true, sourceURL: item.sourceURL)
            let title = draft.metadata("name")
            let script = LxScript(
                id: draft.id,
                name: title.isEmpty ? item.name : title,
                text: item.text,
                enabled: true,
                sourceURL: item.sourceURL
            )
            scripts.append(script)
            succeeded += 1
        }
        if succeeded > 0 { didImportScripts() }
        return (succeeded, urls.count - succeeded)
    }

    @discardableResult
    func importScript(text: String, name: String = "LX", sourceURL: String? = nil) throws -> LxScript {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw URLError(.cannotParseResponse) }
        let normalizedURL = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = LxScript(id: UUID(), name: name, text: text, enabled: true, sourceURL: normalizedURL)
        let title = draft.metadata("name")
        let script = LxScript(
            id: draft.id,
            name: title.isEmpty ? name : title,
            text: text,
            enabled: true,
            sourceURL: normalizedURL
        )
        scripts.append(script)
        didImportScripts()
        return script
    }

    private var pendingDefaults: [LxDefaultSource] {
        LxDefaultSources.pendingDefaultSources(
            defaults: catalog, deletedSlugs: deletedDefaultSlugs, skippedSlugs: skippedDefaultSlugs, existingScripts: scripts
        )
    }

    var hasPendingDefaultSources: Bool { !pendingDefaults.isEmpty }

    var automaticRetryDelay: TimeInterval? {
        guard autoRetryCount < Self.autoCooldowns.count else { return nil }
        return max(0, lastAutoAttempt + Self.autoCooldowns[autoRetryCount] - now())
    }

    // Coalesce recovery events in the app, then recheck any early failures of a slow round.
    // A single delayed retry keeps an edge received during cooldown (e.g. cellular permission).
    func waitForAutomaticRetry() async -> Bool {
        await activeBootstrap?.task.value
        // 冷却时钟为 systemUptime（休眠暂停），Task.sleep 时钟不同；
        // 循环等到冷却真正归零，避免提前唤醒后被 ensure 的 ==0 校验静默吞掉。
        while !Task.isCancelled, hasPendingDefaultSources {
            guard let delay = automaticRetryDelay else { return false }
            if delay <= 0 { break }
            try? await Task.sleep(for: .seconds(delay))
        }
        return !Task.isCancelled && hasPendingDefaultSources && automaticRetryDelay == 0
    }

    func ensureDefaultSources(trigger: SeedTrigger = .startup) async {
        let restoring = trigger == .restore
        let previous = activeBootstrap?.task
        if let previous, !restoring || activeBootstrap?.trigger == .restore {
            await previous.value
            return
        }
        if trigger != .manualRetry && !restoring {
            guard automaticRetryDelay == 0 else { return }
            lastAutoAttempt = now()
            autoRetryCount += 1
        }
        var deletedAtRequest = Set<String>()
        if restoring {
            restoreNotice = nil
            // 只撤销点击恢复时已经缺失的删除记录。
            deletedAtRequest = deletedDefaultSlugs.subtracting(scripts.compactMap { LxDefaultSources.slug(forURL: $0.sourceURL) })
        }
        let task = Task(priority: .utility) { @MainActor in
            // 排队的恢复轮立即接管入口。前一轮退出时不能清掉它，其他调用也会等到恢复完成。
            defer {
                if self.activeBootstrap?.trigger == trigger { self.activeBootstrap = nil }
            }
            await previous?.value
            self.defaultSeedState = .seeding(completed: 0, total: 0)
            // 即使本地清单已齐全，也先发现新目录。失败时沿用上次成功目录或内置清单。
            let data = try? await self.catalogFetcher()
            let fresh = data.flatMap(LxDefaultSources.parseCatalog)
            if let fresh {
                self.catalog = fresh
                self.userDefaults.set(fresh.map(\.slug), forKey: Self.catalogKey)
            }
            if restoring {
                let missing = LxDefaultSources.missingDefaultSourcesForRestore(
                    defaults: self.catalog, existingScripts: self.scripts
                )
                let missingSlugs = Set(missing.map(\.slug))
                let reset = self.activeBootstrap?.deletedAtRequest.intersection(missingSlugs) ?? []
                if !self.deletedDefaultSlugs.isDisjoint(with: reset) {
                    self.deletedDefaultSlugs.subtract(reset)
                    self.persistDeletedDefaults()
                }
                // 前一轮可能刚刚因同名跳过了部分源，恢复时按当前列表重新判断。
                self.skippedDefaultSlugs.subtract(missingSlugs)
                if missing.isEmpty {
                    self.restoreNotice = fresh == nil
                        ? "未能获取最新目录，本地清单中的默认音源均已存在"
                        : "所有默认音源均已存在"
                }
            }
            let pending = self.pendingDefaults
            guard !pending.isEmpty else {
                self.defaultSeedState = .idle
                return
            }
            self.defaultSeedState = .seeding(completed: 0, total: pending.count)
            await self.seed(pending, trigger: trigger)
        }
        activeBootstrap = Bootstrap(trigger: trigger, task: task, deletedAtRequest: deletedAtRequest)
        await task.value
    }

    func restoreDefaultSources() async {
        await ensureDefaultSources(trigger: .restore)
    }

    private func seed(_ pending: [LxDefaultSource], trigger: SeedTrigger) async {
        let total = pending.count
        LogStore.shared.log("默认音源 \(trigger.rawValue)，待补 \(total)，自动轮次 \(autoRetryCount)", category: "LX")
        let health = domainHealth
        let fetch = fetcher
        var imported = 0
        var failed = 0
        var skippedByName = 0
        var firstError: String?
        let batchSize = 4
        for start in stride(from: 0, to: total, by: batchSize) {
            guard !Task.isCancelled else { break }
            let batch = Array(pending[start..<min(start + batchSize, total)])
            // Limit the initial wave to the failure threshold before using the full batch.
            let results = await LxScriptBatchImporter.runBoundedConcurrent(
                items: batch, maxConcurrency: start == 0 ? 3 : batchSize,
                operation: { source in
                    await LxScriptBatchImporter.fetchDefaultScriptWithFallback(
                        source: source, domainHealth: health, fetcher: fetch
                    )
                },
                onProgress: { completed, _ in
                    await MainActor.run {
                        self.defaultSeedState = .seeding(completed: start + completed, total: total)
                    }
                }
            )
            // Re-read user edits after each await. Commit in catalog order, never replace an existing script.
            var available = Set(pendingDefaults.map(\.slug))
            var names = Set(scripts.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            var additions: [LxScript] = []
            for (source, result) in zip(batch, results) {
                guard available.remove(source.slug) != nil else { continue }
                switch result {
                case .failure(let error):
                    failed += 1
                    if firstError == nil { firstError = error.reason }
                case .success(let download):
                    let draft = LxScript(id: UUID(), name: source.slug, text: download.text, enabled: true)
                    let title = draft.metadata("name")
                    let name = title.isEmpty ? source.slug : title
                    guard names.insert(name.lowercased()).inserted else {
                        skippedDefaultSlugs.insert(source.slug)
                        skippedByName += 1
                        LogStore.shared.log("默认音源 \(source.slug) 同名，跳过", category: "LX")
                        continue
                    }
                    additions.append(LxScript(id: draft.id, name: name, text: download.text,
                                              enabled: true, sourceURL: source.canonicalURL))
                    LogStore.shared.log("默认音源 \(source.slug) 命中 \(download.usedHost)", category: "LX")
                }
            }
            if !additions.isEmpty {
                scripts.append(contentsOf: additions)
                imported += additions.count
                orderVersion &+= 1
                persist()
            }
        }

        if trigger == .restore, skippedByName == total {
            restoreNotice = "缺失的 \(skippedByName) 个默认音源均与现有音源同名，已跳过"
        }
        if let firstError, hasPendingDefaultSources {
            defaultSeedState = imported > 0
                ? .partialFailure(imported: imported, failed: failed, lastError: firstError)
                : .failed(failed: failed, lastError: firstError)
        } else {
            defaultSeedState = .idle
        }
        LogStore.shared.log(
            "默认音源 \(trigger.rawValue) 完成，成功 \(imported)，失败 \(failed)，首个错误 \(firstError ?? "无")",
            level: failed > 0 ? .warning : .info, category: "LX"
        )
    }

    /// User toggle only. Probe changes must leave the user's preference intact.
    func setEnabled(id: UUID, enabled: Bool) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        if enabled { manualOff.remove(id) } else { manualOff.insert(id) }
        persistManualOff()
        scripts[i].enabled = enabled
        orderVersion &+= 1
        persist()
    }

    func applyProbe(
        _ results: [UUID: LxProbeResult], trigger: LxProbeTrigger, expectedOrderVersion: UInt64
    ) -> (reordered: Bool, allFailed: Bool) {
        // Re-read toggles after probing. A concurrent edit still vetoes automatic reordering.
        let decision = LxProbeDecision.evaluate(
            results: results, scripts: scripts, manualOff: manualOff, trigger: trigger
        )
        var updated = scripts
        var reordered = false
        if orderVersion == expectedOrderVersion,
           let ordered = LxProbeSort.sortedScripts(scripts, results: results),
           ordered.map(\.id) != scripts.map(\.id) {
            updated = ordered
            reordered = true
        }
        if reordered || !decision.changes.isEmpty {
            for i in updated.indices {
                if let enabled = decision.changes[updated[i].id] {
                    updated[i].enabled = enabled
                }
            }
            scripts = updated
            orderVersion &+= 1
            persist()
        }
        return (reordered, decision.allFailed)
    }

    func pinToTop(id: UUID) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        var source = scripts.remove(at: index)
        source.pinned = true
        scripts.insert(source, at: 0)
        orderVersion &+= 1
        persist()
    }

    func setPinned(id: UUID, pinned: Bool) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        guard scripts[index].pinned != pinned else { return }
        var source = scripts.remove(at: index)
        source.pinned = pinned
        let insertIndex = scripts.prefix(while: \.pinned).count
        scripts.insert(source, at: insertIndex)
        orderVersion &+= 1
        persist()
    }

    func move(id: UUID, to destination: Int) {
        guard let index = scripts.firstIndex(where: { $0.id == id }),
              scripts.indices.contains(destination), destination != index else { return }
        let source = scripts.remove(at: index)
        scripts.insert(source, at: destination)
        orderVersion &+= 1
        persist()
    }

    func delete(id: UUID) {
        delete(ids: [id])
    }

    func delete(ids: Set<UUID>) {
        let removed = scripts.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        let slugs = removed.compactMap { LxDefaultSources.slug(forURL: $0.sourceURL) }
        if !slugs.isEmpty {
            // 即使是恢复期间重新导入又删除的同一源，也以新删除为准。
            activeBootstrap?.deletedAtRequest.subtract(slugs)
            deletedDefaultSlugs.formUnion(slugs)
            persistDeletedDefaults()
        }
        if !manualOff.isDisjoint(with: ids) {
            manualOff.subtract(ids)
            persistManualOff()
        }
        scripts.removeAll { ids.contains($0.id) }
        orderVersion &+= 1
        persist()
    }
}

enum LxProbeResult: Sendable, Equatable {
    case checking
    case available(Int, [String])
    case unavailable(Int, String)
    case timeout(Int)

    var latency: Int? {
        if case .available(let ms, _) = self { return ms }
        return nil
    }
}

enum LxProbeTrigger: Sendable {
    case startup, manual
}

struct LxProbeDecision: Equatable, Sendable {
    let changes: [UUID: Bool]
    let allFailed: Bool

    static func evaluate(
        results: [UUID: LxProbeResult], scripts: [LxScript], manualOff: Set<UUID>, trigger: LxProbeTrigger
    ) -> Self {
        // 仅以当前仍存在的脚本结果判定；探活期间被删源的旧结果不参与。
        let currentResults = scripts.compactMap { results[$0.id] }
        let allFailed = !currentResults.isEmpty && currentResults.allSatisfy {
            switch $0 {
            case .timeout, .unavailable: return true
            case .available, .checking: return false
            }
        }
        // 放行自动禁用须至少有一个可用且最终处于启用态的源：
        // 唯一可用源若被手动关闭（manualOff），不得把其余已启用源全关。
        let hasUsableEnabledSource = scripts.contains {
            results[$0.id]?.latency != nil && ($0.enabled || !manualOff.contains($0.id))
        }
        guard trigger == .manual, hasUsableEnabledSource else {
            return Self(changes: [:], allFailed: allFailed)
        }
        var changes: [UUID: Bool] = [:]
        for script in scripts {
            guard let result = results[script.id] else { continue }
            switch result {
            case .available:
                if !script.enabled && !manualOff.contains(script.id) { changes[script.id] = true }
            case .timeout, .unavailable:
                if script.enabled { changes[script.id] = false }
            case .checking:
                continue
            }
        }
        return Self(changes: changes, allFailed: false)
    }
}

private final class LockedProbeResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: LxProbeResult] = [:]

    func set(_ id: UUID, _ result: LxProbeResult) {
        lock.withLock { values[id] = result }
    }

    func snapshot() -> [UUID: LxProbeResult] {
        lock.withLock { values }
    }
}

/// Coordinates startup auto health-check and manual probe with a shared mutex.
@MainActor
final class LxProbeCoordinator: ObservableObject {
    static let shared = LxProbeCoordinator()

    typealias ProbeRunner = @Sendable (
        [LxScript],
        Int,
        (@Sendable () async -> Void)?,
        @escaping @MainActor @Sendable (UUID, LxProbeResult) -> Void
    ) async -> Void

    @Published private(set) var isProbing = false
    @Published private(set) var results: [UUID: LxProbeResult] = [:]
    @Published private(set) var summary = ""

    private let store: LxScriptStore
    private let isOnline: @MainActor () -> Bool
    private let yieldToPlayback: @Sendable () async -> Void
    private let runner: ProbeRunner

    private var activeTask: Task<[UUID: LxProbeResult], Never>?
    private var probingStartup = false
    private var hasRunStartupProbe = false

    init(
        store: LxScriptStore? = nil,
        isOnline: @escaping @MainActor () -> Bool = { NetworkPathObserver.shared.isConnected },
        yieldToPlayback: @escaping @Sendable () async -> Void = { await PlaybackActivityGate.shared.waitUntilIdle() },
        runner: @escaping ProbeRunner = { scripts, concurrency, beforeEach, onResult in
            await LxScriptEngine.probeAll(
                scripts,
                maxConcurrency: concurrency,
                beforeEach: beforeEach,
                onResult: onResult
            )
        }
    ) {
        self.store = store ?? .shared
        self.isOnline = isOnline
        self.yieldToPlayback = yieldToPlayback
        self.runner = runner
    }

    @discardableResult
    func probeOnStartupIfNeeded() async -> [UUID: LxProbeResult] {
        guard !hasRunStartupProbe else { return results }
        guard !store.scripts.isEmpty else { return [:] }
        guard isOnline() else {
            LogStore.shared.log("当前离线，跳过启动自动音源探活", level: .info, category: "LX")
            return [:]
        }
        hasRunStartupProbe = true
        return await startOrJoin(.startup)
    }

    @discardableResult
    func probeManually() async -> [UUID: LxProbeResult] {
        // 启动轮只测已启用脚本且不改开关，不能替代一键探活。
        if probingStartup { _ = await activeTask?.value }
        guard !Task.isCancelled, !store.scripts.isEmpty else { return [:] }
        return await startOrJoin(.manual)
    }

    private func startOrJoin(_ trigger: LxProbeTrigger) async -> [UUID: LxProbeResult] {
        if let existing = activeTask {
            return await existing.value
        }

        // Disabled scripts must not execute arbitrary JS or HTTP on app launch.
        let isStartup = trigger == .startup
        let snapshot = isStartup ? store.scripts.filter(\.enabled) : store.scripts
        guard !snapshot.isEmpty else { return [:] }
        let startOrderVersion = store.orderVersion
        probingStartup = isStartup
        isProbing = true
        results = [:]
        summary = isStartup ? "正在后台探活音源…" : ""

        let concurrency = isStartup ? 2 : 4
        let beforeEach: (@Sendable () async -> Void)? = isStartup ? yieldToPlayback : nil
        let runner = self.runner
        let priority: TaskPriority = isStartup ? .utility : .userInitiated
        let collected = LockedProbeResults()

        let task = Task<[UUID: LxProbeResult], Never>(priority: priority) { [weak self] in
            await runner(snapshot, concurrency, beforeEach) { [weak self] id, result in
                collected.set(id, result)
                self?.results[id] = result
            }
            let finalResults = collected.snapshot()
            if let self {
                // 汇总仅计当前仍存在的脚本，探活期间被删源不计入。
                let currentIds = Set(self.store.scripts.map(\.id))
                let currentResults = finalResults.filter { currentIds.contains($0.key) }
                let available = currentResults.values.filter { $0.latency != nil }.count
                let outcome = self.store.applyProbe(
                    finalResults, trigger: trigger, expectedOrderVersion: startOrderVersion
                )
                let summary = "探活完成：可用 \(available) / \(currentResults.count)"
                if outcome.allFailed && !isStartup {
                    self.summary = summary + "，已保留原有开关和顺序，请检查网络。"
                } else if available == 0 {
                    self.summary = summary + "（保留原有顺序）"
                } else {
                    self.summary = summary + (outcome.reordered ? "，已按延迟排序" : "")
                }
                if isStartup {
                    LogStore.shared.log(
                        "启动自动音源探活完成：可用 \(available) / \(currentResults.count)",
                        level: .info,
                        category: "LX"
                    )
                }
                self.probingStartup = false
                self.isProbing = false
                self.activeTask = nil
            }
            return finalResults
        }
        activeTask = task
        return await task.value
    }
}

struct LxScriptEngine: Sendable {
    static func probeAll(
        _ scripts: [LxScript],
        maxConcurrency: Int = 4,
        beforeEach: (@Sendable () async -> Void)? = nil,
        onResult: @escaping @MainActor @Sendable (UUID, LxProbeResult) -> Void
    ) async {
        let _: [Void] = await LxScriptBatchImporter.runBoundedConcurrent(
            items: scripts, maxConcurrency: max(1, maxConcurrency),
            operation: { script in
                guard !Task.isCancelled else { return }
                if let beforeEach {
                    await beforeEach()
                }
                guard !Task.isCancelled else { return }
                await onResult(script.id, .checking)
                let result = await probe(script)
                if !Task.isCancelled { await onResult(script.id, result) }
            }
        )
    }

    static func probe(_ script: LxScript) async -> LxProbeResult {
        let text = script.text
        do {
            try LxScriptBatchImporter.validateScriptText(text, contentType: nil)
        } catch let error as LxScriptBatchImporter.DefaultError {
            return .unavailable(0, error.reason)
        } catch {
            return .unavailable(0, error.localizedDescription)
        }
        guard !ScriptExecutionGuard.probes.isStuck(script.id) else {
            return .unavailable(0, "上次探活仍在阻塞")
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let runtime = ScriptRuntime(probing: true)
        let result: String = await withTaskCancellationHandler {
            await withCheckedContinuation { runtime.start(script, nil, "", $0) }
        } onCancel: { runtime.finish("") }
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        if result == "timeout" { return .timeout(ms) }
        guard let platforms = try? JSONDecoder().decode([String].self, from: Data(result.utf8)),
              !platforms.isEmpty else {
            let reason = result.isEmpty || result == "[]" ? "未声明可用平台" : result
            return .unavailable(ms, reason)
        }
        return .available(ms, platforms.map { $0.uppercased() }.sorted())
    }

    static let shared = LxScriptEngine()
    var scripts: [LxScript] {
        get async { await LxScriptStore.shared.scripts }
    }

    func resolve(song: Song, quality: String = "320k") async throws -> ResolvedAudio {
        let active = await scripts.filter(\.enabled)
        let result = await withTaskGroup(of: ResolvedAudio?.self) { group in
            var iterator = active.makeIterator()
            for _ in 0..<4 {
                guard let script = iterator.next() else { break }
                group.addTask { await ScriptSlots.shared.run(script, song, quality, cross: false) }
            }
            for await audio in group {
                if let audio { group.cancelAll(); return audio as ResolvedAudio? }
                if !Task.isCancelled, let script = iterator.next() {
                    group.addTask { await ScriptSlots.shared.run(script, song, quality, cross: false) }
                }
            }
            return nil
        }
        try Task.checkCancellation()
        guard let result else { throw URLError(.resourceUnavailable) }
        return result
    }

    static func run(_ script: LxScript, _ song: Song, _ quality: String) async -> ResolvedAudio? {
        if ScriptExecutionGuard.shared.isStuck(script.id) {
            lxLog("跳过仍在阻塞中的 LX 脚本 [\(script.name)]", level: .warning)
            return nil
        }
        let runtime = ScriptRuntime(allowsCellularAccess: PrefetchNetworkPolicy.allowsCellularAccess)
        let value = await withTaskCancellationHandler {
            await withCheckedContinuation { runtime.start(script, song, quality, $0) }
        } onCancel: { runtime.finish("") }
        guard !Task.isCancelled, let url = playableURL(value) else { return nil }
        return ResolvedAudio(url: url, sourceName: script.name)
    }

    /// 安全编码脚本 HTTP 请求体，避免非合法顶层对象触发 NSJSONSerialization Objective-C 异常崩溃。
    static func encodeRequestBody(_ body: Any) -> Data? {
        if let text = body as? String {
            return Data(text.utf8)
        }
        if let raw = body as? Data {
            return raw
        }
        if body is NSNull {
            return Data("null".utf8)
        }
        if let number = body as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return Data((number.boolValue ? "true" : "false").utf8)
            }
            let doubleVal = number.doubleValue
            guard doubleVal.isFinite else { return nil }
            return Data(number.stringValue.utf8)
        }
        guard JSONSerialization.isValidJSONObject(body) else {
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: body)
    }
}

extension Song {
    var musicInfo: JSONObject {
        let source: String
        var types = [[String: String]]()
        func add(_ type: String, _ hash: String? = nil) {
            var entry = ["type": type]
            if let hash, !hash.isEmpty { entry["hash"] = hash }
            types.append(entry)
        }
        switch platform {
        case .kugou:
            source = "kg"
            add("128k", raw["hash"])
            if let hash = raw["320hash"], !hash.isEmpty { add("320k", hash) }
            if let hash = raw["sqhash"], !hash.isEmpty { add("flac", hash) }
        case .kuwo:
            source = "kw"
            let formats = raw["N_MINFO"] ?? ""
            if formats.contains("bitrate:2000") || formats.contains("format:flac") { add("flac") }
            if formats.contains("bitrate:320") { add("320k") }
            if formats.contains("bitrate:128") { add("128k") }
        case .migu:
            source = "mg"
            let formats = raw["formats"] ?? ""
            if formats.contains("LQ") || formats.contains("PQ") { add("128k") }
            if formats.contains("HQ") { add("320k") }
            if formats.contains("SQ") { add("flac") }
        case .netease, .qq:
            source = platform == .qq ? "tx" : "wy"
            add("128k"); add("320k"); add("flac")
        case .bilibili: source = "bilibili"
        case .ximalaya: source = "xm"
        }
        if types.isEmpty { add("128k") }
        let seconds = Int(exactly: (duration ?? 0).rounded(.down)) ?? 0
        var info: JSONObject = ["source": source, "name": title, "singer": artist, "songmid": platformId,
            "albumName": album ?? "", "albumId": raw["albumId"] ?? "", "types": types, "typeUrl": JSONObject(),
            "_types": Dictionary(uniqueKeysWithValues: types.map { ($0["type"] ?? "", $0) }),
            "interval": seconds > 0 ? String(format: "%ld:%02ld", seconds/60, seconds%60) : ""]
        info["img"] = coverURL?.absoluteString ?? ""
        if platform == .qq, let numericId = raw["id"], !numericId.isEmpty {
            info["songId"] = numericId
        }
        for key in ["hash","copyrightId","contentId","strMediaMid"] {
            if let value = raw[key], !value.isEmpty { info[key] = value }
        }
        return info
    }
}

private func lxLog(_ message: String, level: AppLogLevel = .warning) {
    Task { @MainActor in
        LogStore.shared.log(message, level: level, category: "LX")
    }
}

private final class ScriptExecutionGuard: @unchecked Sendable {
    static let shared = ScriptExecutionGuard()
    static let probes = ScriptExecutionGuard()
    private let lock = NSLock()
    private var stuckScripts = Set<UUID>()

    func isStuck(_ id: UUID) -> Bool {
        lock.withLock { stuckScripts.contains(id) }
    }

    func markStuck(_ id: UUID) {
        lock.withLock { _ = stuckScripts.insert(id) }
    }

    func clearStuck(_ id: UUID) {
        lock.withLock { _ = stuckScripts.remove(id) }
    }
}

private func jsString(_ value: JSValue?) -> String {
    guard let value, !value.isUndefined, !value.isNull else { return "" }
    return value.toString() ?? ""
}

// JSContext stays on queue. The lock protects only completion and HTTP cancellation,
// so the caller can time out even while JavaScript is executing synchronously.
private final class ScriptRuntime: @unchecked Sendable {
    private static let maxResponseBytes = 2 * 1024 * 1024

    // 复用无状态共享会话，仅在脚本结束/超时/取消时取消对应 dataTask，
    // 避免高频并发竞速中反复创建与 invalidateAndCancel 销毁 URLSession 触发 CFNetwork 崩溃。
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = true
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    private static let wifiOnlySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    private let queue = DispatchQueue(label: "echo.lx.javascript")
    private var context: JSContext?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?
    private var stopped = false
    private var evaluating = false
    private var scriptID: UUID?
    // 仅追踪本次运行的在途 dataTask，避免销毁共享 URLSession。Only access under lock.
    private var activeTasks: [UUID: URLSessionDataTask] = [:]

    private let probing: Bool
    private let allowsCellularAccess: Bool
    private let executionGuard: ScriptExecutionGuard
    private var reportingException = false  // 只在 JS 队列访问
    private var probeValue: String?  // 只在 JS 队列访问

    init(probing: Bool = false, allowsCellularAccess: Bool = true) {
        self.probing = probing
        self.allowsCellularAccess = allowsCellularAccess
        executionGuard = probing ? .probes : .shared
    }

    deinit {
        let tasks = lock.withLock {
            let values = Array(activeTasks.values)
            activeTasks.removeAll()
            return values
        }
        for task in tasks {
            task.cancel()
        }
    }

    func start(_ script: LxScript, _ song: Song?, _ quality: String, _ reply: CheckedContinuation<String, Never>) {
        lock.lock()
        if stopped { lock.unlock(); reply.resume(returning: ""); return }
        continuation = reply
        scriptID = script.id
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in self?.finish("", timedOut: true) }
        queue.async { [self] in evaluate(script, song, quality) }
    }

    func finish(_ value: String, timedOut: Bool = false) {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        let wasEvaluating = evaluating
        let id = scriptID
        let reply = continuation
        continuation = nil
        if timedOut && wasEvaluating, let id {
            executionGuard.markStuck(id)
        }
        let tasksToCancel = Array(activeTasks.values)
        activeTasks.removeAll()
        lock.unlock()
        for task in tasksToCancel {
            task.cancel()
        }
        queue.async { [self] in
            if let js = context {
                _ = js.objectForKeyedSubscript("__lxClearAllTimers")?.call(withArguments: [])
                js.exceptionHandler = nil
            }
            context = nil
        }
        reply?.resume(returning: probing && timedOut ? "timeout" : value)
    }

    private func evaluate(_ script: LxScript, _ song: Song?, _ quality: String) {
        guard script.text.utf8.count <= LxScriptBatchImporter.maxScriptBytes else {
            lxLog("LX 脚本过大，已跳过 [\(script.name)] (\(script.text.utf8.count) bytes)")
            finish("")
            return
        }
        guard beginEvaluation() else { return }
        defer { endEvaluation() }
        guard let js = JSContext() else { finish(""); return }
        context = js
        let scriptName = script.name
        js.exceptionHandler = { [weak self] _, exception in
            // 脚本可抛出自定义对象，其 toString() 再次抛错时会重入异常处理器。
            guard let self, !self.reportingException else { return }
            self.reportingException = true
            defer { self.reportingException = false }
            let message = exception?.toString() ?? "Unknown JS exception"
            if self.probing {
                self.finish("脚本异常：" + String(message.prefix(120)))
            } else {
                lxLog("LX 脚本异常 [\(scriptName)]: \(message)")
                self.finish("")
            }
        }
        let done: @convention(block) (JSValue?) -> Void = { [weak self] value in
            self?.finish(jsString(value))
        }
        let http: @convention(block) (JSValue?, JSValue?) -> Void = { [weak self] jsonVal, idVal in
            let json = jsString(jsonVal)
            let id = idVal?.toInt32() ?? 0
            self?.request(json, id: id)
        }
        let delay: @convention(block) (JSValue?, JSValue?) -> Void = { [weak self] idVal, msVal in
            let id = idVal?.toInt32() ?? 0
            let rawMs = msVal?.toDouble() ?? 0
            let seconds = rawMs.isFinite ? min(2, max(0, rawMs / 1000)) : 0
            self?.queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.deliver(id, "", true)
            }
        }
        let hash: @convention(block) (JSValue?, JSValue?) -> String = { algVal, inputVal in
            digest(jsString(algVal), jsString(inputVal))
        }
        let aes: @convention(block) (JSValue?, JSValue?, JSValue?, JSValue?) -> String = { textVal, modeVal, keyVal, ivVal in
            encrypt(jsString(textVal), jsString(modeVal), jsString(keyVal), jsString(ivVal))
        }
        let logError: @convention(block) (JSValue?) -> Void = { value in
            let message = jsString(value)
            if !message.isEmpty {
                lxLog("LX 脚本异常 [\(scriptName)]: \(message)")
            }
        }
        if probing {
            let inited: @convention(block) (JSValue?) -> Void = { [weak self] value in
                self?.probeValue = jsString(value)
            }
            js.setObject(inited, forKeyedSubscript: "__probeInited" as NSString)
        } else {
            js.setObject(done, forKeyedSubscript: "__done" as NSString)
        }
        js.setObject(http, forKeyedSubscript: "__http" as NSString)
        js.setObject(delay, forKeyedSubscript: "__delay" as NSString)
        js.setObject(hash, forKeyedSubscript: "__hash" as NSString)
        js.setObject(aes, forKeyedSubscript: "__aes" as NSString)
        js.setObject(logError, forKeyedSubscript: "__logError" as NSString)
        js.setObject(["name": script.name, "author": script.metadata("author"), "version": script.metadata("version"),
                      "rawScript": script.text], forKeyedSubscript: "__lxScriptInfo" as NSString)
        js.evaluateScript(Self.shim)
        guard !lock.withLock({ stopped }), js.exception == nil else { finish(""); return }
        js.evaluateScript(script.text)
        guard !lock.withLock({ stopped }), js.exception == nil else { finish(""); return }
        // 等顶层脚本执行成功后再接受握手，避免 inited 后抛错被误报为可用。
        guard let song else {
            if let probeValue { finish(probeValue) }
            return
        }
        js.objectForKeyedSubscript("__start")?.call(withArguments: [song.musicInfo, quality])
        if js.exception != nil { finish("") }
    }

    private func beginEvaluation() -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            evaluating = true
            return true
        }
    }

    private func endEvaluation() {
        lock.withLock {
            evaluating = false
            if let id = scriptID { executionGuard.clearStuck(id) }
        }
    }

    private func deliver(_ id: Int32, _ body: String, _ ok: Bool) {
        guard let js = context, beginEvaluation() else { return }
        defer { endEvaluation() }
        js.objectForKeyedSubscript("__deliver")?.call(withArguments: [id, body, ok])
        if js.exception != nil { finish("") }
        else if let probeValue { finish(probeValue) }
    }

    private func request(_ json: String, id: Int32) {
        guard !lock.withLock({ stopped }) else { return }
        guard let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? JSONObject,
              let url = URL(string: input.string("url")), ["http","https"].contains(url.scheme?.lowercased() ?? "") else {
            queue.async { [weak self] in self?.deliver(id, "Invalid URL", false) }
            return
        }
        let options = input.object("options")
        let timeout = Double(options.string("timeout")) ?? 5000
        var request = URLRequest(url: url, timeoutInterval: timeout > 0 ? min(5,timeout/1000) : 5)
        request.allowsCellularAccess = allowsCellularAccess
        request.setValue("Mozilla/5.0 (Linux; Android 13; Mobile)", forHTTPHeaderField: "User-Agent")
        for (key, value) in options.object("headers") { request.setValue(String(describing: value), forHTTPHeaderField: key) }
        let method = options.string("method").uppercased()
        if ["POST","PUT","PATCH"].contains(method) {
            request.httpMethod = method
            if let form = options["form"] as? JSONObject {
                request.httpBody = Data(query(form.mapValues { String(describing: $0) }).utf8)
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            } else if let body = options["body"] {
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                }
                request.httpBody = LxScriptEngine.encodeRequestBody(body)
            }
        }
        let taskID = UUID()
        let completion: @Sendable (Data?, URLResponse?, Error?) -> Void = { [weak self] data, response, error in
            guard let self else { return }
            let isStopped = self.lock.withLock {
                self.activeTasks.removeValue(forKey: taskID)
                return self.stopped
            }
            guard !isStopped else { return }
            var message = error?.localizedDescription ?? "HTTP failure"
            var ok = false
            if let http = response as? HTTPURLResponse, let data {
                if data.count > Self.maxResponseBytes {
                    message = "Response too large"
                    ok = false
                } else {
                    var headers = [String:String]()
                    for (key, value) in http.allHeaderFields { headers[String(describing: key).lowercased()] = String(describing: value) }
                    let object: JSONObject = ["statusCode":http.statusCode, "headers":headers, "body":String(decoding:data, as:UTF8.self)]
                    if let bytes = try? JSONSerialization.data(withJSONObject: object) {
                        message = String(decoding:bytes, as:UTF8.self)
                        ok = error == nil
                    }
                }
            }
            self.queue.async { [weak self, message, ok] in self?.deliver(id, message, ok) }
        }
        // finish() can run during JSON parsing or header construction. Check again
        // and register the task atomically with respect to finish() cancellation.
        let activeSession = allowsCellularAccess ? Self.sharedSession : Self.wifiOnlySession
        let taskToStart: URLSessionDataTask? = lock.withLock {
            guard !stopped else { return nil }
            let task = activeSession.dataTask(with: request, completionHandler: completion)
            activeTasks[taskID] = task
            return task
        }
        taskToStart?.resume()
    }

    // Adapted from Echo Android LxShim.kt (GPL-3.0).
    private static let shim = #"""
(function () {
  function noop() {}
  globalThis.console = { log: noop, info: noop, warn: noop, error: noop, debug: noop, trace: noop };
  if (typeof globalThis.window === 'undefined') globalThis.window = globalThis;
  if (typeof globalThis.self === 'undefined') globalThis.self = globalThis;
  if (typeof globalThis.global === 'undefined') globalThis.global = globalThis;
  var handler = null, sources = {}, pending = {}, serial = 0, pendingStart = null, resolvedOnce = false;
  function safeDone(val) {
    if (resolvedOnce) return;
    resolvedOnce = true;
    try { __done(val == null ? '' : String(val)); } catch (e) {}
  }
  function safeLogError(err) {
    try {
      var msg = (err && (err.stack || err.message)) ? String(err.stack || err.message) : String(err || 'Unknown JS error');
      if (typeof __logError === 'function') __logError(msg);
    } catch (e) {}
  }
  function safeHttp(json, id) {
    try { __http(json == null ? '' : String(json), Number(id) || 0); } catch (e) {
      globalThis.__deliver(id, String(e && e.message || e || 'HTTP bridge error'), false);
    }
  }
  function safeDelay(id, ms) {
    try {
      var n = Number(ms);
      __delay(Number(id) || 0, isFinite(n) ? n : 0);
    } catch (e) {
      globalThis.__deliver(id, '', true);
    }
  }
  function safeHash(alg, input) {
    try { return String(__hash(String(alg), input == null ? '' : String(input))); } catch (e) { return ''; }
  }
  function safeAes(data, mode, key, iv) {
    try { return String(__aes(data == null ? '' : String(data), String(mode), key == null ? '' : String(key), iv == null ? '' : String(iv))); } catch (e) { return ''; }
  }
  function __lxOnInited(json) {
    var payload = {};
    try { payload = JSON.parse(json) || {}; sources = payload.sources || {}; } catch (e) { sources = {}; }
    if (typeof __probeInited === 'function') {
      if (payload.status === false) __probeInited(String(payload.message || '脚本初始化失败'));
      else __probeInited(JSON.stringify(Object.keys(sources)));
    }
  }
  function __lxOnUpdateAlert() {}
  function bridge(send) {
    return new Promise((resolve,reject) => {
      const id = ++serial;
      pending[id] = [resolve,reject];
      try { send(id); } catch (e) {
        delete pending[id];
        reject(e);
      }
    });
  }
  function __lxHttp(json) { return bridge(id => safeHttp(json, id)); }
  function __lxDelay(timer,ms) { return bridge(id => safeDelay(id, ms)); }
  globalThis.__deliver = (id,body,ok) => {
    const pair = pending[id];
    delete pending[id];
    if (pair) {
      try { pair[ok ? 0 : 1](body); } catch (e) {}
    }
  };
  function runResolve(musicInfo, quality) {
    try {
      const source = musicInfo && musicInfo.source;
      if (!source || !handler) return safeDone('');
      if (Object.keys(sources).length && !sources[source]) return safeDone('');
      let types = (sources[source] || {}).qualitys;
      if (!Array.isArray(types) || !types.length) types = ['128k','320k','flac'];
      const type = types.includes(quality) ? quality : types[types.length-1];
      __lxResolve(JSON.stringify({source,action:'musicUrl',info:{type,musicInfo}}))
        .then(json => {
          try {
            const value = JSON.parse(json) || {};
            const flagged = [value.isTrial, value.isPreview, value.is_free_part, value.restricted]
              .some(flag => flag === true || flag === 1 || flag === '1' || flag === 'true');
            safeDone(flagged || value.freeTrialInfo ? '' : value.url || '');
          } catch (e) { safeLogError(e); safeDone(''); }
        })
        .catch(err => { safeLogError(err); safeDone(''); });
    } catch (e) {
      safeLogError(e);
      safeDone('');
    }
  }
  globalThis.__start = (musicInfo, quality) => {
    try {
      const source = musicInfo && musicInfo.source;
      if (!source) return safeDone('');
      if (handler) {
        runResolve(musicInfo, quality);
        return;
      }
      pendingStart = { musicInfo: musicInfo, quality: quality };
      // Give microtasks a chance to register lx.on('request', ...); if no async work is pending, exit promptly.
      Promise.resolve().then(function () {
        if (resolvedOnce || handler) return;
        if (Object.keys(pending).length === 0 && Object.keys(timers).length === 0) {
          pendingStart = null;
          safeDone('');
        }
      });
    } catch (e) {
      safeLogError(e);
      safeDone('');
    }
  };
  function tryParse(text) {
    if (typeof text !== 'string') return text;
    try { return JSON.parse(text); } catch (e) { return text; }
  }
  function b64encode(str) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var bytes = unescape(encodeURIComponent(String(str)));
    var out = '';
    for (var p = 0; p < bytes.length; p += 3) {
      var a = bytes.charCodeAt(p);
      var bb = p + 1 < bytes.length ? bytes.charCodeAt(p + 1) : 0;
      var c = p + 2 < bytes.length ? bytes.charCodeAt(p + 2) : 0;
      out += chars[a >> 2] + chars[((a & 3) << 4) | (bb >> 4)] +
        (p + 1 < bytes.length ? chars[((bb & 15) << 2) | (c >> 6)] : '=') +
        (p + 2 < bytes.length ? chars[c & 63] : '=');
    }
    return out;
  }
  function b64decode(b64) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var clean = String(b64).replace(/[^A-Za-z0-9+/=]/g, '');
    var bytes = '';
    for (var p = 0; p < clean.length; p += 4) {
      var a = chars.indexOf(clean[p]);
      var bb = chars.indexOf(clean[p + 1]);
      var c = clean[p + 2] === '=' ? -1 : chars.indexOf(clean[p + 2]);
      var d = clean[p + 3] === '=' ? -1 : chars.indexOf(clean[p + 3]);
      bytes += String.fromCharCode((a << 2) | (bb >> 4));
      if (c >= 0) bytes += String.fromCharCode(((bb & 15) << 4) | (c >> 2));
      if (d >= 0) bytes += String.fromCharCode(((c & 3) << 6) | d);
    }
    if (arguments[1]) return bytes;
    try { return decodeURIComponent(escape(bytes)); } catch (e) { return bytes; }
  }
  // ---- 定时器 polyfill（QuickJS 本身没有 setTimeout，LX 源脚本普遍会用）----
  // 宿主提供 __lxDelay(id, ms) -> Promise 与 __lxCancelDelay(id)；
  // 恢复播放时脚本在解析链里调用 setTimeout 曾直接 ReferenceError 全失败
  var timers = {};
  var nextTimerId = 1;
  function scheduleTimer(fn, delay, args, repeat) {
    if (typeof fn !== 'function') return 0;
    var ms = Number(delay);
    if (!isFinite(ms) || ms < 0) ms = 0;
    var id = nextTimerId++;
    var state = { active: true, ticks: 0 };
    timers[id] = state;
    // 一次性运行时只活几秒：长定时（如 token 刷新）不实际调度，
    // 否则宿主 delay 协程会拖住脚本加载/校验直到超时
    if (ms > 5000) return id;
    function tick() {
      __lxDelay(id, ms).then(function () {
        if (!state.active) return;
        try { fn.apply(null, args); } catch (e) { /* 定时器回调异常不拖垮解析链 */ }
        if (repeat && state.active && ++state.ticks < 50) tick();
        else if (!repeat) { state.active = false; delete timers[id]; }
      }).catch(function () { /* 宿主已取消（clear/运行时关闭） */ });
    }
    tick();
    return id;
  }
  function clearTimer(id) {
    var state = timers[id];
    if (state) { state.active = false; delete timers[id]; }
    if (typeof __lxCancelDelay === 'function') __lxCancelDelay(id);
  }
  globalThis.setTimeout = function (fn, delay) {
    return scheduleTimer(fn, delay, Array.prototype.slice.call(arguments, 2), false);
  };
  globalThis.setInterval = function (fn, delay) {
    return scheduleTimer(fn, delay, Array.prototype.slice.call(arguments, 2), true);
  };
  globalThis.clearTimeout = clearTimer;
  globalThis.clearInterval = clearTimer;
  globalThis.__lxClearAllTimers = function () {
    Object.keys(timers).forEach(function (key) { clearTimer(Number(key)); });
  };
  globalThis.atob = s => b64decode(s,true);
  var lx = {
    EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
    env: 'mobile',
    version: '2.0.0',
    currentScriptInfo: globalThis.__lxScriptInfo || {},
    on: function (event, fn) {
      if (event === 'request' && typeof fn === 'function') {
        handler = fn;
        if (pendingStart && !resolvedOnce) {
          var req = pendingStart;
          pendingStart = null;
          Promise.resolve().then(function () {
            if (!resolvedOnce) runResolve(req.musicInfo, req.quality);
          });
        }
      }
    },
    send: function (event, data) {
      try {
        if (event === 'inited') __lxOnInited(JSON.stringify(data || {}));
        else if (event === 'updateAlert') __lxOnUpdateAlert(JSON.stringify(data || {}));
      } catch (e) {}
    },
    request: function (url, options, callback) {
      if (typeof options === 'function') { callback = options; options = {}; }
      options = options || {};
      var payload;
      try { payload = JSON.stringify({ url: url == null ? '' : String(url), options: options }); }
      catch (e) {
        if (typeof callback === 'function') {
          try { callback(e, null, null); } catch (ce) {}
        }
        return function () {};
      }
      __lxHttp(payload)
        .then(function (respJson) {
          var resp = tryParse(respJson);
          if (!resp || typeof resp !== 'object') resp = { statusCode: 0, headers: {}, body: '' };
          var body = tryParse(resp.body);
          if (typeof callback === 'function') {
            try { callback(null, { statusCode: resp.statusCode, headers: resp.headers || {}, body: body }, body); }
            catch (ce) {}
          }
        })
        .catch(function (err) {
          if (typeof callback === 'function') {
            try { callback(err && err.message ? err : new Error(String(err)), null, null); }
            catch (ce) {}
          }
        });
      return function () {};
    },
    utils: {
      buffer: {
        from: function (str, encoding) {
          if (encoding === 'base64') return b64decode(str);
          return String(str);
        },
        bufToString: function (buf, encoding) {
          if (encoding === 'base64') return (buf && buf.base64) || b64encode(buf);
          if (encoding === 'hex') return Array.from(String(buf), c => (c.charCodeAt(0) & 0xff).toString(16).padStart(2,'0')).join('');
          return String(buf);
        }
      },
      crypto: {
        md5: s => safeHash('md5', s),
        sha1: s => safeHash('sha1', s),
        sha256: s => safeHash('sha256', s),
        sha384: s => safeHash('sha384', s),
        sha512: s => safeHash('sha512', s),
        aesEncrypt: function(data, mode, key, iv) {
          const encoded = safeAes(data, mode, key, iv);
          if (!encoded) throw Error('Invalid AES parameters');
          return {base64:encoded, toString:()=>atob(encoded)};
        },
        rsaEncrypt: function () { throw new Error('rsaEncrypt not supported in Echo'); }
      },
      zlib: {
        inflate: function () { throw new Error('zlib not supported in Echo'); },
        deflate: function () { throw new Error('zlib not supported in Echo'); }
      }
    }
  };
  globalThis.lx = lx;
  globalThis.__lxResolve = function (payloadJson) {
    if (!handler) return Promise.reject(new Error('源脚本未注册 request 处理器'));
    var payload;
    try { payload = JSON.parse(payloadJson); }
    catch (e) { return Promise.reject(e); }
    return Promise.resolve()
      .then(function () { return handler(payload); })
      .then(function (result) {
        if (typeof result === 'string') return JSON.stringify({ url: result });
        if (result && typeof result.url === 'string') return JSON.stringify(result);
        if (result && typeof result.lyric === 'string') return JSON.stringify(result);
        return JSON.stringify({ url: '' });
      });
  };
})();
"""#
}

// Shared across playback, prefetch and fixed-source resolution. Waiting does not
// consume the JavaScript timeout. A cancelled waiter never owns a second slot.
actor ScriptSlots {
    static let shared = ScriptSlots()
    private struct Ticket {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var regular = [Ticket]()
    private var crossQueue = [Ticket]()
    private var occupied = 0
    private var burst = 0

    func run(_ script: LxScript, _ song: Song, _ quality: String, cross: Bool) async -> ResolvedAudio? {
        guard !Task.isCancelled else { return nil }
        let id = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                let ticket = Ticket(id: id, continuation: continuation)
                if cross { crossQueue.append(ticket) } else { regular.append(ticket) }
                grantNext()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        guard granted else { return nil }
        defer {
            occupied -= 1
            grantNext()
        }
        guard !Task.isCancelled else { return nil }
        return await LxScriptEngine.run(script, song, quality)
    }

    private func cancel(_ id: UUID) {
        if let index = crossQueue.firstIndex(where: { $0.id == id }) {
            crossQueue.remove(at: index).continuation.resume(returning: false)
        } else if let index = regular.firstIndex(where: { $0.id == id }) {
            regular.remove(at: index).continuation.resume(returning: false)
        }
    }

    private func grantNext() {
        guard let lane = ScriptLane.next(occupied: occupied, cross: !crossQueue.isEmpty,
                                         regular: !regular.isEmpty, burst: burst) else {
            if occupied < 4 { burst = 0 }
            return
        }
        occupied += 1
        if lane == .cross {
            if !regular.isEmpty { burst += 1 }
            crossQueue.removeFirst().continuation.resume(returning: true)
        } else {
            burst = 0
            regular.removeFirst().continuation.resume(returning: true)
        }
    }
}
