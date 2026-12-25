import SwiftUI
import UIKit

/// 通用三平台扫码登录弹层（网易云 / QQ音乐[QQ+微信双通道] / 酷狗）
@MainActor
struct PlatformQrLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    let platform: CredentialPlatform
    let onComplete: (String) -> Void

    @State private var qqChannel: QqMusicLoginChannel = .qq
    @State private var qrImage: UIImage?
    @State private var statusText = "正在获取二维码…"
    @State private var subtleHint: String?
    @State private var errorMessage: String?
    @State private var isExpired = false
    @State private var isNetworkPaused = false
    @State private var isLoading = false
    @State private var pollTask: Task<Void, Never>?
    @State private var flowGeneration = 0
    @State private var resumePollAction: (() -> Void)?

    private static let maxConsecutiveErrors = 10
    private static let maxErrorStreakSeconds: TimeInterval = 30
    private static let maxWeChatErrorStreakSeconds: TimeInterval = 90

    private static func pollDelayNanoseconds(
        consecutiveErrors: Int,
        baseNanoseconds: UInt64 = 2_000_000_000
    ) -> UInt64 {
        switch consecutiveErrors {
        case 0: return baseNanoseconds
        case 1: return max(baseNanoseconds, 2_000_000_000)
        case 2: return 3_000_000_000
        default: return 5_000_000_000
        }
    }

    private var scanSubtitle: String {
        switch platform {
        case .netease:
            return "使用网易云音乐 App 扫码"
        case .qq:
            return qqChannel == .qq ? "使用手机 QQ 扫码" : "使用微信扫码"
        case .kugou:
            return "使用酷狗音乐 App 扫码"
        case .bilibili:
            return "使用哔哩哔哩 App 扫码"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                PlatformQrLoginHeaderView(
                    platform: platform,
                    subtitle: scanSubtitle
                )

                if platform == .qq {
                    Picker("登录通道", selection: $qqChannel) {
                        ForEach(QqMusicLoginChannel.allCases) { channel in
                            Text(channel.displayName).tag(channel)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isLoading)
                    .padding(.horizontal, 24)
                    .onChange(of: qqChannel) { _, _ in
                        startQrFlow()
                    }
                }

                Spacer(minLength: 8)

                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .frame(width: 228, height: 228)

                    if let qrImage {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 196, height: 196)
                            .opacity(isExpired ? 0.25 : 1.0)
                    } else if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "qrcode")
                            .font(.system(size: 56))
                            .foregroundStyle(.secondary)
                    }

                    if isExpired {
                        Button {
                            startQrFlow()
                        } label: {
                            Label("刷新二维码", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                VStack(spacing: 6) {
                    Text(statusText)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                    if let subtleHint {
                        Text(subtleHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 24)

                HStack(spacing: 12) {
                    if isNetworkPaused, let resume = resumePollAction {
                        Button {
                            resume()
                        } label: {
                            Label("继续等待", systemImage: "play.circle")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button {
                        startQrFlow()
                    } label: {
                        Label("重新获取二维码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.echoBorderlessCapsule)
                    .disabled(isLoading)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("\(platform.displayName)扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                startQrFlow()
            }
            .onDisappear {
                flowGeneration += 1
                pollTask?.cancel()
                pollTask = nil
            }
        }
    }

    private func startQrFlow() {
        flowGeneration += 1
        let gen = flowGeneration
        pollTask?.cancel()
        isLoading = true
        isExpired = false
        isNetworkPaused = false
        resumePollAction = nil
        subtleHint = nil
        errorMessage = nil
        qrImage = nil
        statusText = "正在获取二维码…"

        pollTask = Task {
            switch platform {
            case .netease:
                await runNeteaseFlow(generation: gen)
            case .qq:
                await runQqFlow(channel: qqChannel, generation: gen)
            case .kugou:
                await runKugouFlow(generation: gen)
            case .bilibili:
                isLoading = false
                errorMessage = "请使用哔哩哔哩专用扫码入口"
            }
        }
    }

    // MARK: - Netease Flow

    private func runNeteaseFlow(generation: Int) async {
        let client = NeteaseQrLoginClient()
        let session: NeteaseQrLoginSession
        do {
            session = try await client.createSession()
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            LogStore.shared.log(
                "[platform=netease][stage=create] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            isLoading = false
            statusText = "网易云扫码：获取二维码失败"
            errorMessage = "网易云扫码：获取二维码失败，请刷新重试"
            return
        }

        guard !Task.isCancelled, generation == flowGeneration else { return }
        qrImage = BiliQrCodeGenerator.image(from: session.qrContent)
        isLoading = false
        statusText = "请使用网易云音乐 App 扫描二维码"

        let deadline = Date().addingTimeInterval(180)
        await pollNeteaseLoop(client: client, session: session, deadline: deadline, generation: generation)
    }

    private func pollNeteaseLoop(
        client: NeteaseQrLoginClient,
        session: NeteaseQrLoginSession,
        deadline: Date,
        generation: Int
    ) async {
        var consecutiveErrors = 0
        var firstErrorAt: Date?

        while !Task.isCancelled, generation == flowGeneration {
            let delay = Self.pollDelayNanoseconds(consecutiveErrors: consecutiveErrors, baseNanoseconds: 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, generation == flowGeneration else { return }

            if Date() >= deadline {
                statusText = "网易云扫码：二维码已过期，请刷新"
                subtleHint = nil
                errorMessage = nil
                isNetworkPaused = false
                isExpired = true
                return
            }

            do {
                let state = try await client.poll(session: session, onConfirmed: {
                    guard !Task.isCancelled, generation == flowGeneration else { return }
                    statusText = "登录成功，正在保存…"
                    subtleHint = nil
                    errorMessage = nil
                })
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors = 0
                firstErrorAt = nil
                subtleHint = nil
                isNetworkPaused = false

                switch state {
                case .waiting:
                    statusText = "请使用网易云音乐 App 扫描二维码"
                    errorMessage = nil
                case .scanned:
                    statusText = "已扫码，请在手机上确认登录"
                    errorMessage = nil
                case .expired:
                    statusText = "网易云扫码：二维码已过期，请刷新"
                    errorMessage = nil
                    isExpired = true
                    return
                case .failed(let reason):
                    LogStore.shared.log("[platform=netease][stage=poll] failed", level: .warning, category: "QrLogin")
                    statusText = "网易云扫码：登录失败，请刷新二维码重试"
                    errorMessage = reason.isEmpty ? nil : reason
                    isExpired = true
                    return
                case .success(let cookieHeader):
                    statusText = "登录成功，正在保存…"
                    await handleNeteaseSuccess(cookieHeader: cookieHeader, generation: generation)
                    return
                }
            } catch {
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors += 1
                let now = Date()
                if firstErrorAt == nil { firstErrorAt = now }
                LogStore.shared.log(
                    "[platform=netease][stage=poll] attempt=\(consecutiveErrors) \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                let streakExceeded = consecutiveErrors >= Self.maxConsecutiveErrors
                    || now.timeIntervalSince(firstErrorAt ?? now) >= Self.maxErrorStreakSeconds
                if streakExceeded {
                    if now >= deadline {
                        statusText = "网易云扫码：二维码已过期，请刷新"
                        subtleHint = nil
                        isExpired = true
                    } else {
                        statusText = "网易云扫码：网络不稳定，暂时无法获取登录状态"
                        subtleHint = "若已在手机上确认登录，可点击「继续等待」重试"
                        errorMessage = nil
                        isNetworkPaused = true
                        resumePollAction = {
                            isNetworkPaused = false
                            subtleHint = "网易云扫码：网络不稳定，正在重试"
                            pollTask?.cancel()
                            pollTask = Task {
                                await pollNeteaseLoop(
                                    client: client,
                                    session: session,
                                    deadline: deadline,
                                    generation: generation
                                )
                            }
                        }
                    }
                    return
                }
                if consecutiveErrors >= 2 {
                    subtleHint = "网易云扫码：网络不稳定，正在重试"
                }
            }
        }
    }

    private func handleNeteaseSuccess(cookieHeader: String, generation: Int) async {
        isLoading = true
        guard NeteaseAccountAPI.hasLogin(cookieHeader: cookieHeader) else {
            isLoading = false
            statusText = "登录未完成"
            errorMessage = "未获取到有效的 MUSIC_U 凭据，请刷新二维码重试。"
            isExpired = true
            return
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        guard PlatformCredentialStore.shared.saveCredential(cookieHeader, for: .netease) else {
            isLoading = false
            statusText = "保存失败"
            errorMessage = "保存网易云音乐凭据至 Keychain 失败。"
            return
        }
        PlatformProfileStorage.clear(for: .netease)

        do {
            let profile = try await NeteaseAccountAPI.fetchProfile(cookieHeader: cookieHeader)
            guard !Task.isCancelled, generation == flowGeneration else { return }
            PlatformProfileStorage.save(profile, for: .netease)
            let displayNick = profile.nickname.isEmpty ? "已登录" : profile.nickname
            onComplete("已登录网易云音乐（\(displayNick)），凭据已保存至 Keychain。")
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            onComplete("已保存网易云音乐凭据，资料同步失败：\(error.localizedDescription)")
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        dismiss()
    }

    // MARK: - QQ Music Flow (QQ + WeChat)

    private func runQqFlow(channel: QqMusicLoginChannel, generation: Int) async {
        let client = QqMusicQrLoginClient()
        let session: QqMusicQrSession
        do {
            session = try await client.createSession(channel: channel)
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            LogStore.shared.log(
                "[platform=qq][channel=\(channel.rawValue)][stage=create] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            isLoading = false
            statusText = "QQ音乐扫码：获取二维码失败"
            errorMessage = "QQ音乐扫码：获取二维码失败，请刷新重试"
            return
        }

        guard !Task.isCancelled, generation == flowGeneration else { return }
        switch session {
        case .qq(let imageData):
            guard let img = UIImage(data: imageData) else {
                LogStore.shared.log("QQ二维码图片数据损坏", level: .warning, category: "QrLogin")
                isLoading = false
                statusText = "获取二维码失败"
                errorMessage = "登录失败，请刷新二维码重试"
                isExpired = true
                return
            }
            qrImage = img
            statusText = "请使用手机 QQ 扫描二维码"
        case .wechat(_, let qrContent):
            qrImage = BiliQrCodeGenerator.image(from: qrContent)
            statusText = "请使用微信扫描二维码"
        }
        isLoading = false

        let deadline = Date().addingTimeInterval(180)
        await pollQqLoop(client: client, channel: channel, deadline: deadline, generation: generation)
    }

    private func pollQqLoop(
        client: QqMusicQrLoginClient,
        channel: QqMusicLoginChannel,
        deadline: Date,
        generation: Int
    ) async {
        var consecutiveErrors = 0
        var firstErrorAt: Date?
        while !Task.isCancelled, generation == flowGeneration {
            let baseDelay: UInt64 = (channel == .wechat) ? 500_000_000 : 1_500_000_000
            let delay = Self.pollDelayNanoseconds(consecutiveErrors: consecutiveErrors, baseNanoseconds: baseDelay)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, generation == flowGeneration else { return }

            if Date() >= deadline {
                statusText = "QQ音乐扫码：二维码已过期，请刷新"
                subtleHint = nil
                errorMessage = nil
                isNetworkPaused = false
                isExpired = true
                return
            }

            do {
                let remaining = deadline.timeIntervalSinceNow
                let state = try await client.poll(channel: channel, timeoutInterval: remaining, onConfirmed: {
                    guard !Task.isCancelled, generation == flowGeneration else { return }
                    statusText = "登录成功，正在保存…"
                    subtleHint = nil
                    errorMessage = nil
                })
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors = 0
                firstErrorAt = nil
                subtleHint = nil
                isNetworkPaused = false

                switch state {
                case .waiting:
                    statusText = channel == .qq ? "请使用手机 QQ 扫描二维码" : "请使用微信扫描二维码"
                    errorMessage = nil
                case .scanned:
                    statusText = "已扫码，请在手机上确认登录"
                    errorMessage = nil
                case .expired:
                    statusText = "QQ音乐扫码：二维码已过期，请刷新"
                    errorMessage = nil
                    isExpired = true
                    return
                case .failed(let reason):
                    LogStore.shared.log("[platform=qq][channel=\(channel.rawValue)][stage=poll] failed", level: .warning, category: "QrLogin")
                    statusText = "QQ音乐扫码：登录失败，请刷新二维码重试"
                    errorMessage = reason.isEmpty ? nil : reason
                    isExpired = true
                    return
                case .success(let bundle):
                    statusText = "登录成功，正在保存…"
                    await handleQqSuccess(bundle: bundle, generation: generation)
                    return
                }
            } catch {
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors += 1
                let now = Date()
                if firstErrorAt == nil { firstErrorAt = now }
                LogStore.shared.log(
                    "[platform=qq][channel=\(channel.rawValue)][stage=poll] attempt=\(consecutiveErrors) \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                let maxStreakSeconds = (channel == .wechat) ? Self.maxWeChatErrorStreakSeconds : Self.maxErrorStreakSeconds
                let streakExceeded = consecutiveErrors >= Self.maxConsecutiveErrors
                    || now.timeIntervalSince(firstErrorAt ?? now) >= maxStreakSeconds
                if streakExceeded {
                    if now >= deadline {
                        statusText = "QQ音乐扫码：二维码已过期，请刷新"
                        subtleHint = nil
                        isExpired = true
                    } else {
                        statusText = "QQ音乐扫码：网络不稳定，暂时无法获取登录状态"
                        subtleHint = "若已在手机上确认登录，可点击「继续等待」重试"
                        errorMessage = nil
                        isNetworkPaused = true
                        resumePollAction = {
                            isNetworkPaused = false
                            subtleHint = "QQ音乐扫码：网络不稳定，正在重试"
                            pollTask?.cancel()
                            pollTask = Task {
                                await pollQqLoop(
                                    client: client,
                                    channel: channel,
                                    deadline: deadline,
                                    generation: generation
                                )
                            }
                        }
                    }
                    return
                }
                if consecutiveErrors >= 2 {
                    subtleHint = "QQ音乐扫码：网络不稳定，正在重试"
                }
            }
        }
    }

    private func handleQqSuccess(bundle: QqMusicAuthBundle, generation: Int) async {
        isLoading = true
        guard bundle.isLoggedIn, let rawJSON = bundle.toJSONString() else {
            isLoading = false
            statusText = "登录未完成"
            errorMessage = "未获取到有效的 QQ音乐登录凭据 (musicId/musicKey)。"
            isExpired = true
            return
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        guard PlatformCredentialStore.shared.saveCredential(rawJSON, for: .qq) else {
            isLoading = false
            statusText = "保存失败"
            errorMessage = "保存 QQ音乐凭据至 Keychain 失败。"
            return
        }
        PlatformProfileStorage.clear(for: .qq)

        do {
            let profile = try await QqMusicAccountAPI.fetchProfile(credential: rawJSON)
            guard !Task.isCancelled, generation == flowGeneration else { return }
            PlatformProfileStorage.save(profile, for: .qq)
            let displayNick = profile.nickname.isEmpty ? "已登录" : profile.nickname
            onComplete("已登录 QQ 音乐（\(displayNick)），凭据已保存至 Keychain。")
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            if !bundle.nickname.isEmpty || !bundle.avatarUrl.isEmpty {
                let fallback = PlatformProfile(
                    userId: String(bundle.musicId),
                    nickname: bundle.nickname,
                    avatarURL: bundle.avatarUrl
                )
                PlatformProfileStorage.save(fallback, for: .qq)
                let label = bundle.nickname.isEmpty ? "已登录" : bundle.nickname
                onComplete("已登录 QQ 音乐（\(label)），但补全资料失败：\(error.localizedDescription)")
            } else {
                onComplete("已保存 QQ 音乐凭据，资料同步失败：\(error.localizedDescription)")
            }
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        dismiss()
    }

    // MARK: - Kugou Flow

    private func runKugouFlow(generation: Int) async {
        let client = KugouQrLoginClient()
        let session: KugouQrSession
        do {
            session = try await client.createSession()
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            LogStore.shared.log(
                "[platform=kugou][stage=create] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            isLoading = false
            statusText = "酷狗音乐扫码：获取二维码失败"
            errorMessage = "酷狗音乐扫码：获取二维码失败，请刷新重试"
            return
        }

        guard !Task.isCancelled, generation == flowGeneration else { return }
        qrImage = BiliQrCodeGenerator.image(from: session.qrContent)
        isLoading = false
        statusText = "请使用酷狗音乐 App 扫描二维码"

        let deadline = Date().addingTimeInterval(180)
        await pollKugouLoop(client: client, session: session, deadline: deadline, generation: generation)
    }

    private func pollKugouLoop(
        client: KugouQrLoginClient,
        session: KugouQrSession,
        deadline: Date,
        generation: Int
    ) async {
        var consecutiveErrors = 0
        var firstErrorAt: Date?

        while !Task.isCancelled, generation == flowGeneration {
            let delay = Self.pollDelayNanoseconds(consecutiveErrors: consecutiveErrors)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, generation == flowGeneration else { return }

            if Date() >= deadline {
                statusText = "酷狗音乐扫码：二维码已过期，请刷新"
                subtleHint = nil
                errorMessage = nil
                isNetworkPaused = false
                isExpired = true
                return
            }

            do {
                let state = try await client.poll(session: session)
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors = 0
                firstErrorAt = nil
                subtleHint = nil
                isNetworkPaused = false

                switch state {
                case .waiting:
                    statusText = "请使用酷狗音乐 App 扫描二维码"
                    errorMessage = nil
                case .scanned:
                    statusText = "已扫码，请在手机上确认登录"
                    errorMessage = nil
                case .expired:
                    statusText = "酷狗音乐扫码：二维码已过期，请刷新"
                    errorMessage = nil
                    isExpired = true
                    return
                case .failed:
                    LogStore.shared.log("[platform=kugou][stage=poll] failed", level: .warning, category: "QrLogin")
                    statusText = "酷狗音乐扫码：登录失败，请刷新二维码重试"
                    errorMessage = nil
                    isExpired = true
                    return
                case .success(let bundle):
                    statusText = "登录成功，正在保存凭据并获取资料…"
                    await handleKugouSuccess(bundle: bundle, generation: generation)
                    return
                }
            } catch {
                guard !Task.isCancelled, generation == flowGeneration else { return }
                consecutiveErrors += 1
                let now = Date()
                if firstErrorAt == nil { firstErrorAt = now }
                LogStore.shared.log(
                    "[platform=kugou][stage=poll] attempt=\(consecutiveErrors) \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                let streakExceeded = consecutiveErrors >= Self.maxConsecutiveErrors
                    || now.timeIntervalSince(firstErrorAt ?? now) >= Self.maxErrorStreakSeconds
                if streakExceeded {
                    if now >= deadline {
                        statusText = "酷狗音乐扫码：二维码已过期，请刷新"
                        subtleHint = nil
                        isExpired = true
                    } else {
                        statusText = "酷狗音乐扫码：网络不稳定，暂时无法获取登录状态"
                        subtleHint = "若已在手机上确认登录，可点击「继续等待」重试"
                        errorMessage = nil
                        isNetworkPaused = true
                        resumePollAction = {
                            isNetworkPaused = false
                            subtleHint = "酷狗音乐扫码：网络不稳定，正在重试"
                            pollTask?.cancel()
                            pollTask = Task {
                                await pollKugouLoop(
                                    client: client,
                                    session: session,
                                    deadline: deadline,
                                    generation: generation
                                )
                            }
                        }
                    }
                    return
                }
                if consecutiveErrors >= 2 {
                    subtleHint = "酷狗音乐扫码：网络不稳定，正在重试"
                }
            }
        }
    }

    private func handleKugouSuccess(bundle: KugouAuthBundle, generation: Int) async {
        isLoading = true
        guard bundle.isLoggedIn, let rawJSON = bundle.toJSONString() else {
            isLoading = false
            statusText = "登录未完成"
            errorMessage = "未获取到有效的酷狗登录凭据 (userid/token)。"
            isExpired = true
            return
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        guard PlatformCredentialStore.shared.saveCredential(rawJSON, for: .kugou) else {
            isLoading = false
            statusText = "保存失败"
            errorMessage = "保存酷狗音乐凭据至 Keychain 失败。"
            return
        }
        PlatformProfileStorage.clear(for: .kugou)

        do {
            let profile = try await KugouAccountAPI.fetchProfile(credential: rawJSON)
            guard !Task.isCancelled, generation == flowGeneration else { return }
            PlatformProfileStorage.save(profile, for: .kugou)
            let displayNick = profile.nickname.isEmpty ? "已登录" : profile.nickname
            onComplete("已登录酷狗音乐（\(displayNick)），凭据已保存至 Keychain。")
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else { return }
            if !bundle.nickname.isEmpty || !bundle.avatarUrl.isEmpty {
                let fallback = PlatformProfile(
                    userId: String(bundle.userId),
                    nickname: bundle.nickname,
                    avatarURL: bundle.avatarUrl
                )
                PlatformProfileStorage.save(fallback, for: .kugou)
                let label = bundle.nickname.isEmpty ? "已登录" : bundle.nickname
                onComplete("已登录酷狗音乐（\(label)），但补全资料失败：\(error.localizedDescription)")
            } else {
                onComplete("已保存酷狗音乐凭据，资料同步失败：\(error.localizedDescription)")
            }
        }
        guard !Task.isCancelled, generation == flowGeneration else { return }
        dismiss()
    }
}
