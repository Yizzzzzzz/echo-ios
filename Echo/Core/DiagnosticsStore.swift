import Combine
import Darwin
import Foundation
import UIKit

enum AppLogLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    var id: String { rawValue }
}

struct AppLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    let timestamp: Date
    let level: AppLogLevel
    let category: String
    let message: String
}

struct CrashRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    let timestamp: Date
    let kind: String
    let summary: String
    let details: String
}

enum LogSanitizer {
    static func sanitize(_ raw: String) -> String {
        var text = raw
        let patterns: [(String, String)] = [
            ("(?i)(bearer\\s+)[A-Za-z0-9._~+/=-]+", "$1[REDACTED]"),
            ("(?i)(basic\\s+)[A-Za-z0-9+/=]+", "$1[REDACTED]"),
            ("(?i)(token|password|passwd|secret|cookie|pat|music_u|sessdata|bili_jct|p_skey|skey|qrsig|qqmusic_key|qm_keyst|musickey|authst)\\s*[:=]\\s*[^\\s,;\"']+", "$1=[REDACTED]")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
            }
        }
        return text
    }
}

@MainActor
final class LogStore: ObservableObject {
    static let shared = LogStore()
    static let maxEntries = 1000

    @Published private(set) var entries: [AppLogEntry] = []
    private let fileURL: URL

    init(directory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        fileURL = dir.appendingPathComponent("app_logs.json")
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }

    func log(_ message: String, level: AppLogLevel = .info, category: String = "App") {
        let safeMessage = LogSanitizer.sanitize(message)
        let entry = AppLogEntry(timestamp: Date(), level: level, category: category, message: safeMessage)
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    func exportText() -> String {
        let formatter = ISO8601DateFormatter()
        return entries.map { entry in
            "[\(formatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(entry.category)] \(entry.message)"
        }.joined(separator: "\n")
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([AppLogEntry].self, from: data) else {
            return
        }
        entries = Array(decoded.suffix(Self.maxEntries))
    }

    private let writes = DispatchQueue(label: "echo.entries", qos: .utility)
    private var pendingSave: Task<Void, Never>?

    private func save() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self else { return }
            self.writes.async { [snapshot = self.entries, url = self.fileURL] in
                try? JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            }
        }
    }
}

private var echoCrashMarkerPathCString: UnsafeMutablePointer<CChar>?

@MainActor
final class CrashAndSafeModeManager: ObservableObject {
    static let shared = CrashAndSafeModeManager()
    static let failureCountKey = "echo.startup.consecutiveFailures"
    static let developerModeKey = "echo.developerMode.enabled"

    @Published private(set) var crashes: [CrashRecord] = []
    @Published var shouldEnterSafeMode: Bool = false
    @Published private(set) var safeModeReason: String = ""

    private let crashesURL: URL
    private let markerURL: URL
    private var handlersInstalled = false

    init(directory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        crashesURL = dir.appendingPathComponent("crashes.json")
        markerURL = dir.appendingPathComponent("last_crash_marker.txt")
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        loadCrashes()
    }

    func installHandlersAndEvaluateLaunch() {
        consumePreviousCrashMarker()

        let defaults = UserDefaults.standard
        let failures = defaults.integer(forKey: Self.failureCountKey) + 1
        defaults.set(failures, forKey: Self.failureCountKey)

        if failures >= 3 {
            shouldEnterSafeMode = true
            safeModeReason = "检测到连续 \(failures) 次启动未正常完成，已自动进入安全模式。"
            LogStore.shared.log(safeModeReason, level: .warning, category: "SafeMode")
        }

        guard !handlersInstalled else { return }
        handlersInstalled = true

        if echoCrashMarkerPathCString == nil {
            echoCrashMarkerPathCString = strdup(markerURL.path)
        }

        // 164 原生信号崩溃捕获不做，原生崩溃日志由系统 .ips 负责；此处仅保留 NSException 捕获与连续启动失败安全模式（155/157）。
        NSSetUncaughtExceptionHandler { exception in
            guard let path = echoCrashMarkerPathCString else { return }
            let fileURL = URL(fileURLWithPath: String(cString: path))
            let stack = exception.callStackSymbols.prefix(12).joined(separator: "\n")
            let content = "EXCEPTION:\(exception.name.rawValue)\nREASON:\(exception.reason ?? "unknown")\n\(stack)"
            try? content.data(using: .utf8)?.write(to: fileURL, options: .atomic)
        }
    }

    func markLaunchHealthy() {
        UserDefaults.standard.set(0, forKey: Self.failureCountKey)
    }

    func exitSafeModeNormally() {
        markLaunchHealthy()
        shouldEnterSafeMode = false
        safeModeReason = ""
    }

    func clearCrashes() {
        crashes.removeAll()
        saveCrashes()
    }

    func buildDiagnosticBundleText() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? AppVersionInfo.fallbackVersion
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let system = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"

        var lines: [String] = []
        lines.append("=== Echo iOS Diagnostic Bundle ===")
        lines.append("Generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("App Version: \(version) (\(build))")
        lines.append("System: \(system)")
        lines.append("")
        lines.append("--- Settings Summary (Sanitized) ---")
        let defaults = UserDefaults.standard.dictionaryRepresentation()
        for key in defaults.keys.sorted() where key.hasPrefix("echo.") {
            let lower = key.lowercased()
            if lower.contains("token") || lower.contains("password") || lower.contains("secret") || lower.contains("cookie") {
                continue
            }
            lines.append("\(key) = \(LogSanitizer.sanitize(String(describing: defaults[key] ?? "")))")
        }
        lines.append("")
        lines.append("--- Crash Records (\(crashes.count)) ---")
        for crash in crashes.prefix(20) {
            lines.append("[\(ISO8601DateFormatter().string(from: crash.timestamp))] [\(crash.kind)] \(crash.summary)")
        }
        lines.append("")
        lines.append("--- Recent Logs (\(LogStore.shared.entries.count)) ---")
        lines.append(LogStore.shared.exportText())
        return lines.joined(separator: "\n")
    }

    func resetGeneralSettings() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("echo.") {
            if key == Self.developerModeKey { continue }
            defaults.removeObject(forKey: key)
        }
        LogStore.shared.log("已通过安全模式重置应用设置", level: .info, category: "SafeMode")
    }

    func clearLyricsOverrides() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("echo.lyrics.") {
            defaults.removeObject(forKey: key)
        }
        LogStore.shared.log("已重置歌词偏好与覆盖设置", level: .info, category: "SafeMode")
    }

    private func consumePreviousCrashMarker() {
        guard FileManager.default.fileExists(atPath: markerURL.path),
              let content = try? String(contentsOf: markerURL, encoding: .utf8) else {
            return
        }
        try? FileManager.default.removeItem(at: markerURL)
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let kind = trimmed.hasPrefix("SIGNAL:") ? "Signal" : "NSException"
        let firstLine = trimmed.split(separator: "\n").first.map(String.init) ?? "上次运行异常退出"
        let record = CrashRecord(
            timestamp: Date(),
            kind: kind,
            summary: LogSanitizer.sanitize(firstLine),
            details: LogSanitizer.sanitize(trimmed)
        )
        crashes.insert(record, at: 0)
        if crashes.count > 50 {
            crashes = Array(crashes.prefix(50))
        }
        saveCrashes()
        LogStore.shared.log("检测到上次崩溃标记：\(firstLine)", level: .error, category: "Crash")
    }

    private func loadCrashes() {
        guard let data = try? Data(contentsOf: crashesURL),
              let decoded = try? JSONDecoder().decode([CrashRecord].self, from: data) else {
            return
        }
        crashes = decoded
    }

    private func saveCrashes() {
        guard let data = try? JSONEncoder().encode(crashes) else { return }
        try? data.write(to: crashesURL, options: .atomic)
    }
}
