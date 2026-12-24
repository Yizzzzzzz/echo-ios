import Foundation
import WebKit

struct NeteaseYdDeviceSnapshot: Sendable, Equatable {
    var token: String = ""
    var sDeviceId: String = ""
    var cookies: [String: String] = [:]
}

@MainActor
enum NeteaseYdDeviceTokenProvider {
    private static let originURL = URL(string: "https://music.163.com/")!
    private static let appId = "9d0ef7e0905d422cba1ecf7e73d77e67"
    private nonisolated static let bridgeName = "__ECHO_NETEASE_YD_BRIDGE__"
    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/149.0.0.0 Safari/537.36 Edg/149.0.0.0"

    private static let totalTimeout: TimeInterval = 20.0
    private static let pageTimeout: TimeInterval = 15.0
    private static let readyTimeout: TimeInterval = 12.0
    private static let tokenTimeout: TimeInterval = 12.0
    private static let readyPollIntervalNs: UInt64 = 400_000_000

    private static let readyCheckScript = """
    (function() {
      try {
        return JSON.stringify({
          ready: typeof createNEFingerprint === 'function'
        });
      } catch (error) {
        return JSON.stringify({
          ready: false,
          error: String(error)
        });
      }
    })();
    """

    private static var requestTokenScript: String {
        """
        (function() {
          try {
            if (typeof createNEFingerprint !== 'function') {
              window.webkit.messageHandlers.\(bridgeName).postMessage(
                JSON.stringify({error: 'createNEFingerprint missing'})
              );
              return 'missing';
            }
            var instance = createNEFingerprint({appId: '\(appId)', timeout: 6000});
            instance.getToken().then(function(result) {
              window.webkit.messageHandlers.\(bridgeName).postMessage(
                JSON.stringify({
                  token: (result && result.token) || '',
                  keys: result ? Object.keys(result) : []
                })
              );
            }).catch(function(error) {
              window.webkit.messageHandlers.\(bridgeName).postMessage(
                JSON.stringify({error: String(error)})
              );
            });
            return 'started';
          } catch (error) {
            window.webkit.messageHandlers.\(bridgeName).postMessage(
              JSON.stringify({error: String(error)})
            );
            return 'error';
          }
        })();
        """
    }

    static func getSnapshot() async -> NeteaseYdDeviceSnapshot {
        LogStore.shared.log(
            "[platform=netease][stage=ydToken] start",
            level: .info,
            category: "QrLogin"
        )

        let deadline = Date().addingTimeInterval(totalTimeout)
        func remaining() -> TimeInterval {
            max(0, deadline.timeIntervalSinceNow)
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let coordinator = Coordinator()
        config.userContentController.add(coordinator, name: bridgeName)

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: config)
        webView.customUserAgent = desktopUA
        webView.navigationDelegate = coordinator

        defer {
            coordinator.cancelPending()
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: bridgeName)
            webView.navigationDelegate = nil
        }

        // Phase 1: Load https://music.163.com/
        webView.load(URLRequest(url: originURL))
        let pageLoaded = await coordinator.waitForLoad(timeout: min(pageTimeout, remaining()))
        LogStore.shared.log(
            "[platform=netease][stage=ydToken] pageLoaded=\(pageLoaded)",
            level: pageLoaded ? .info : .warning,
            category: "QrLogin"
        )
        guard pageLoaded, !Task.isCancelled else {
            return NeteaseYdDeviceSnapshot()
        }

        // Phase 2: Poll until createNEFingerprint is ready
        let apiReady = await waitForFingerprintReady(
            webView: webView,
            timeout: min(readyTimeout, remaining())
        )
        LogStore.shared.log(
            "[platform=netease][stage=ydToken] apiReady=\(apiReady)",
            level: apiReady ? .info : .warning,
            category: "QrLogin"
        )
        guard apiReady, !Task.isCancelled else {
            let cookies = await readFilteredCookies()
            let fallback = NeteaseYdDeviceSnapshot(
                token: "",
                sDeviceId: cookies["sDeviceId"] ?? "",
                cookies: cookies
            )
            logFinished(fallback)
            return fallback
        }

        // Phase 3: Request ydDeviceToken via JS bridge
        var rawPayload: String?
        do {
            _ = try await webView.evaluateJavaScript(requestTokenScript)
            rawPayload = await coordinator.waitForToken(timeout: min(tokenTimeout, remaining()))
        } catch {
            // 脚本本身已 try/catch 并经 bridge 回报 error；走到这里说明页面已不可用，不再等满超时
            LogStore.shared.log(
                "[platform=netease][stage=ydToken] evaluateTokenScript failed",
                level: .warning,
                category: "QrLogin"
            )
        }
        if let rawPayload, let jsError = Self.parseTokenError(rawPayload) {
            LogStore.shared.log(
                "[platform=netease][stage=ydToken] jsError=\(String(jsError.prefix(80)))",
                level: .warning,
                category: "QrLogin"
            )
        }

        let token = rawPayload.flatMap(Self.parseTokenMessage) ?? ""
        let cookies = await readFilteredCookies()
        let snapshot = NeteaseYdDeviceSnapshot(
            token: token,
            sDeviceId: cookies["sDeviceId"] ?? "",
            cookies: cookies
        )
        logFinished(snapshot)
        return snapshot
    }

    private static func waitForFingerprintReady(webView: WKWebView, timeout: TimeInterval) async -> Bool {
        let phaseDeadline = Date().addingTimeInterval(timeout)
        while Date() < phaseDeadline {
            if Task.isCancelled { return false }
            if let raw = try? await webView.evaluateJavaScript(readyCheckScript) as? String,
               let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (obj["ready"] as? Bool) == true {
                return true
            }
            if Date() >= phaseDeadline || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: readyPollIntervalNs)
        }
        return false
    }

    private static func readFilteredCookies() async -> [String: String] {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return Self.filterCookies(all)
    }

    private static func logFinished(_ snapshot: NeteaseYdDeviceSnapshot) {
        LogStore.shared.log(
            "[platform=netease][stage=ydToken] finished tokenLength=\(snapshot.token.count) " +
                "sDeviceIdLength=\(snapshot.sDeviceId.count) cookieKeys=\(snapshot.cookies.keys.sorted())",
            level: .info,
            category: "QrLogin"
        )
    }

    // MARK: - Pure Helpers (internal for unit tests)

    nonisolated static func filterCookies(_ cookies: [HTTPCookie]) -> [String: String] {
        var result: [String: String] = [:]
        for cookie in cookies {
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard domain == "163.com" || domain.hasSuffix(".163.com") else { continue }
            let name = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            result[name] = value
        }
        return result
    }

    nonisolated static func parseTokenMessage(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let error = obj["error"] as? String, !error.isEmpty {
            return nil
        }
        guard let token = obj["token"] as? String else {
            return nil
        }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func parseTokenError(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = obj["error"] as? String else {
            return nil
        }
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - WKWebView Coordinator

    // WKNavigationDelegate/WKScriptMessageHandler 回调都在主队列，wait* 只从 @MainActor 调用，
    // 内部状态实际只在主线程访问；不用 @MainActor 隔离类 conform 非隔离协议（严格并发下会报错），
    // 与仓库里 PlatformRedirectCookieDelegate 的 @unchecked Sendable 模式一致。
    private final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, @unchecked Sendable {
        private var loadContinuation: CheckedContinuation<Bool, Never>?
        private var loadCompleted = false
        private var loadSucceeded = false

        private var tokenContinuation: CheckedContinuation<String?, Never>?
        private var tokenCompleted = false
        private var tokenPayload: String?

        func waitForLoad(timeout: TimeInterval) async -> Bool {
            if loadCompleted { return loadSucceeded }
            if timeout <= 0 || Task.isCancelled { return false }

            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                self?.finishLoad(success: false)
            }
            defer { timeoutTask.cancel() }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if self.loadCompleted {
                        continuation.resume(returning: self.loadSucceeded)
                    } else if Task.isCancelled {
                        self.loadCompleted = true
                        self.loadSucceeded = false
                        continuation.resume(returning: false)
                    } else {
                        self.loadContinuation = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.finishLoad(success: false)
                }
            }
        }

        func waitForToken(timeout: TimeInterval) async -> String? {
            if tokenCompleted { return tokenPayload }
            if timeout <= 0 || Task.isCancelled { return nil }

            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                self?.finishToken(payload: nil)
            }
            defer { timeoutTask.cancel() }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if self.tokenCompleted {
                        continuation.resume(returning: self.tokenPayload)
                    } else if Task.isCancelled {
                        self.tokenCompleted = true
                        self.tokenPayload = nil
                        continuation.resume(returning: nil)
                    } else {
                        self.tokenContinuation = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.finishToken(payload: nil)
                }
            }
        }

        func cancelPending() {
            finishLoad(success: false)
            finishToken(payload: nil)
        }

        private func finishLoad(success: Bool) {
            guard !loadCompleted else { return }
            loadCompleted = true
            loadSucceeded = success
            let cont = loadContinuation
            loadContinuation = nil
            cont?.resume(returning: success)
        }

        private func finishToken(payload: String?) {
            guard !tokenCompleted else { return }
            tokenCompleted = true
            tokenPayload = payload
            let cont = tokenContinuation
            tokenContinuation = nil
            cont?.resume(returning: payload)
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finishLoad(success: true)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishLoad(success: false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishLoad(success: false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finishLoad(success: false)
            finishToken(payload: nil)
        }

        // MARK: WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == bridgeName else { return }
            finishToken(payload: message.body as? String)
        }
    }
}
