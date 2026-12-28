import Photos
import SwiftUI
import UIKit

/// 同机扫码存图提示与二维码导出辅助（四平台共用）
enum QrAlbumScanHelper {
    static func appDisplayName(
        for platform: CredentialPlatform,
        qqChannel: QqMusicLoginChannel = .qq
    ) -> String {
        switch platform {
        case .netease: return "网易云音乐 App"
        case .qq: return qqChannel == .qq ? "手机 QQ" : "微信"
        case .kugou: return "酷狗音乐 App"
        case .bilibili: return "哔哩哔哩 App"
        case .ximalaya: return "喜马拉雅 App"
        }
    }

    static func sameDeviceHint(
        for platform: CredentialPlatform,
        qqChannel: QqMusicLoginChannel = .qq
    ) -> String {
        "同机扫码：保存二维码到相册后，打开\(appDisplayName(for: platform, qqChannel: qqChannel))「扫一扫 → 相册」识别登录"
    }

    static func savedNotice(
        for platform: CredentialPlatform,
        qqChannel: QqMusicLoginChannel = .qq
    ) -> String {
        "已保存到相册，请打开\(appDisplayName(for: platform, qqChannel: qqChannel))「扫一扫 → 相册」识别二维码"
    }

    /// 添加白色静区并放大至清晰分辨率，确保各平台 App 扫相册稳定识别。
    static func exportableImage(from qrImage: UIImage) -> UIImage {
        let canvasSide: CGFloat = 600
        let padding: CGFloat = 48
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasSide, height: canvasSide))
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: canvasSide, height: canvasSide))
            ctx.cgContext.interpolationQuality = .none
            let drawRect = CGRect(
                x: padding,
                y: padding,
                width: canvasSide - padding * 2,
                height: canvasSide - padding * 2
            )
            qrImage.draw(in: drawRect)
        }
    }
}

enum QrPhotoSaveResult: Equatable, Sendable {
    case saved(String)
    case permissionDenied(String)
    case failed(String)

    var message: String {
        switch self {
        case .saved(let text), .permissionDenied(let text), .failed(let text):
            return text
        }
    }

    var isError: Bool {
        switch self {
        case .saved: return false
        case .permissionDenied, .failed: return true
        }
    }
}

enum QrPhotoSaver {
    static func saveToAlbum(
        _ qrImage: UIImage,
        platform: CredentialPlatform,
        qqChannel: QqMusicLoginChannel = .qq
    ) async -> QrPhotoSaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return .permissionDenied("未获得相册写入权限，请在系统「设置 → 隐私与安全性 → 照片」开启写入权限后重试。")
        }
        let imageToSave = QrAlbumScanHelper.exportableImage(from: qrImage)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: imageToSave)
            }
            return .saved(QrAlbumScanHelper.savedNotice(for: platform, qqChannel: qqChannel))
        } catch {
            return .failed("保存失败：\(error.localizedDescription)")
        }
    }
}

/// 通用平台扫码登录弹层（网易云 / QQ音乐[QQ+微信双通道] / 酷狗 / 喜马拉雅）
@MainActor
struct PlatformQrLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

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
    @State private var isSavingQr = false
    @State private var saveQrResult: QrPhotoSaveResult?
    @State private var pollTask: Task<Void, Never>?
    @State private var flowGeneration = 0
    @State private var activeXimalayaSessionToken: UUID?
    @State private var activeXimalayaSession: XimalayaQrSession?
    @State private var ximalayaQrClient: XimalayaQrSessionClient?
    @State private var ximalayaLifecycle = XimalayaQrLifecycleState()
    @State private var resumePollAction: (() -> Void)?
    @State private var overwriteConfirmation = DestructiveConfirmationState<CredentialPlatform>()
    @State private var overwriteConfirmed = false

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
        case .ximalaya:
            return "使用喜马拉雅 App 扫码"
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
                    if let saveQrResult {
                        Text(saveQrResult.message)
                            .font(.caption)
                            .foregroundStyle(saveQrResult.isError ? Color.red : Color.green)
                            .multilineTextAlignment(.center)
                    } else if qrImage != nil && !isExpired {
                        Text(QrAlbumScanHelper.sameDeviceHint(for: platform, qqChannel: qqChannel))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                    if let qrImage, !isExpired {
                        Button {
                            saveCurrentQr(qrImage)
                        } label: {
                            Label(isSavingQr ? "保存中…" : "保存二维码", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading || isSavingQr)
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
            .echoDestructiveConfirmation($overwriteConfirmation) { target in
                DestructiveConfirmationSpec(
                    title: "覆盖已有\(target.displayName)凭据？",
                    message: "扫码登录成功后将覆盖当前保存的\(target.displayName)凭据与账号资料，旧凭据无法恢复。",
                    confirmTitle: "继续扫码登录"
                )
            } onConfirm: { _ in
                overwriteConfirmed = true
                startQrFlow()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard platform == .ximalaya else { return }
                handleXimalayaScenePhaseChange(newPhase)
            }
            .onDisappear {
                flowGeneration += 1
                invalidateXimalayaQrSession()
                pollTask?.cancel()
                pollTask = nil
            }
        }
    }

    private func invalidateXimalayaQrSession() {
        activeXimalayaSessionToken = nil
        activeXimalayaSession = nil
        ximalayaLifecycle.reset()
        if let oldClient = ximalayaQrClient {
            ximalayaQrClient = nil
            Task { await oldClient.invalidate() }
        }
    }

    private func startQrFlow() {
        // 已有凭据时扫码成功将覆盖 Keychain，未确认前任何入口都不启动流程。
        if !overwriteConfirmed,
           DestructiveActionPolicy.requiresCookieOverwriteConfirmation(
               existingCredentialLength: PlatformCredentialStore.shared.meta(for: platform).length
           ) {
            statusText = "已有登录凭据，确认后开始扫码"
            overwriteConfirmation.request(platform)
            return
        }
        flowGeneration += 1
        let gen = flowGeneration
        invalidateXimalayaQrSession()
        pollTask?.cancel()
        isLoading = true
        isExpired = false
        isNetworkPaused = false
        resumePollAction = nil
        subtleHint = nil
        errorMessage = nil
        saveQrResult = nil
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
            case .ximalaya:
                await runXimalayaFlow(generation: gen)
            }
        }
    }

    private func saveCurrentQr(_ image: UIImage) {
        guard !isSavingQr else { return }
        isSavingQr = true
        saveQrResult = nil
        let currentChannel = qqChannel
        Task {
            let result = await QrPhotoSaver.saveToAlbum(image, platform: platform, qqChannel: currentChannel)
            isSavingQr = false
            saveQrResult = result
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

    // MARK: - Ximalaya Flow

    private func handleXimalayaScenePhaseChange(_ phase: ScenePhase) {
        let event: XimalayaQrSceneEvent
        switch phase {
        case .active: event = .active
        case .inactive: event = .inactive
        case .background: event = .background
        @unknown default: event = .inactive
        }
        let action = ximalayaLifecycle.handleSceneChange(event)
        switch action {
        case .none:
            break
        case .pausePolling:
            // 仅 .background 暂停新轮询，不累计错误，保留二维码与会话。
            if activeXimalayaSession != nil {
                pollTask?.cancel()
                pollTask = nil
            }
        case .resumeImmediatePoll:
            guard let client = ximalayaQrClient,
                  let session = activeXimalayaSession,
                  activeXimalayaSessionToken == session.sessionToken,
                  !isExpired else {
                return
            }
            isNetworkPaused = false
            resumePollAction = nil
            subtleHint = nil
            errorMessage = nil
            let gen = flowGeneration
            pollTask?.cancel()
            pollTask = Task {
                await pollXimalayaLoop(
                    client: client,
                    session: session,
                    generation: gen,
                    immediateFirstPoll: true
                )
            }
        }
    }

    private func runXimalayaFlow(generation: Int) async {
        let client = XimalayaQrSessionClient()
        ximalayaQrClient = client

        let created: (session: XimalayaQrSession, httpStatus: Int, setCookieKeys: [String])
        do {
            created = try await client.createQrSession()
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else {
                await client.invalidate()
                return
            }
            LogStore.shared.log(
                XimalayaQrDiagnosticLog.format(
                    stage: "create",
                    qrId: nil,
                    createdAt: nil,
                    wasBackgrounded: ximalayaLifecycle.wasBackgrounded,
                    backgroundDuration: ximalayaLifecycle.totalBackgroundDuration,
                    httpStatus: nil,
                    ret: nil,
                    msg: nil,
                    setCookieKeys: [],
                    transportError: XimalayaQrDiagnosticLog.transportErrorSummary(for: error),
                    foregroundPollSeq: 0
                ),
                level: .warning,
                category: "QrLogin"
            )
            await client.invalidate()
            if ximalayaQrClient === client { ximalayaQrClient = nil }
            isLoading = false
            statusText = "喜马拉雅扫码：获取二维码失败"
            errorMessage = (error is URLError) ? XimalayaError.networkError(nil).localizedDescription : error.localizedDescription
            return
        }

        let session = created.session
        guard !Task.isCancelled, generation == flowGeneration else {
            await client.invalidate()
            return
        }

        LogStore.shared.log(
            XimalayaQrDiagnosticLog.format(
                stage: "create",
                qrId: session.qrId,
                createdAt: session.createdAt,
                wasBackgrounded: ximalayaLifecycle.wasBackgrounded,
                backgroundDuration: ximalayaLifecycle.totalBackgroundDuration,
                httpStatus: created.httpStatus,
                ret: 0,
                msg: "ok",
                setCookieKeys: created.setCookieKeys,
                transportError: nil,
                foregroundPollSeq: 0
            ),
            level: .info,
            category: "QrLogin"
        )

        guard let imageData = XimalayaClient.decodeQrImageData(from: session.imageBase64),
              let image = UIImage(data: imageData) else {
            LogStore.shared.log(
                XimalayaQrDiagnosticLog.format(
                    stage: "create",
                    qrId: session.qrId,
                    createdAt: session.createdAt,
                    wasBackgrounded: ximalayaLifecycle.wasBackgrounded,
                    backgroundDuration: ximalayaLifecycle.totalBackgroundDuration,
                    httpStatus: created.httpStatus,
                    ret: 0,
                    msg: "invalid_qr_png",
                    setCookieKeys: created.setCookieKeys,
                    transportError: nil,
                    foregroundPollSeq: 0
                ),
                level: .warning,
                category: "QrLogin"
            )
            await client.invalidate()
            if ximalayaQrClient === client { ximalayaQrClient = nil }
            ximalayaLifecycle.markTerminal()
            isLoading = false
            statusText = "喜马拉雅扫码：获取二维码失败"
            errorMessage = "二维码图片解析失败，请刷新重试"
            isExpired = true
            return
        }

        activeXimalayaSessionToken = session.sessionToken
        activeXimalayaSession = session
        qrImage = image
        isLoading = false
        statusText = "请使用喜马拉雅 App 扫描二维码"

        guard !ximalayaLifecycle.isInBackground else { return }
        await pollXimalayaLoop(
            client: client,
            session: session,
            generation: generation,
            immediateFirstPoll: false
        )
    }

    private func pollXimalayaLoop(
        client: XimalayaQrSessionClient,
        session: XimalayaQrSession,
        generation: Int,
        immediateFirstPoll: Bool
    ) async {
        var skipNextDelay = immediateFirstPoll

        while !Task.isCancelled, generation == flowGeneration {
            if skipNextDelay {
                skipNextDelay = false
            } else {
                let delay = Self.pollDelayNanoseconds(consecutiveErrors: ximalayaLifecycle.consecutiveErrors)
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled,
                  generation == flowGeneration,
                  !ximalayaLifecycle.isInBackground,
                  !ximalayaLifecycle.isTerminal else {
                return
            }

            guard XimalayaQrSessionGuard.canContinuePolling(
                session: session,
                activeSessionToken: activeXimalayaSessionToken
            ) else {
                return
            }

            let fgSeq = ximalayaLifecycle.nextForegroundPollSeq()
            do {
                let result = try await client.pollQrSession(session)
                guard !Task.isCancelled, generation == flowGeneration else { return }

                let logLevel: AppLogLevel
                switch result.status {
                case .waiting, .scanned, .success:
                    logLevel = .info
                case .expired, .failed:
                    logLevel = .warning
                }
                LogStore.shared.log(
                    XimalayaQrDiagnosticLog.format(
                        stage: "poll",
                        qrId: session.qrId,
                        createdAt: session.createdAt,
                        wasBackgrounded: ximalayaLifecycle.wasBackgrounded,
                        backgroundDuration: ximalayaLifecycle.totalBackgroundDuration,
                        httpStatus: result.httpStatus,
                        ret: result.ret,
                        msg: result.msg,
                        setCookieKeys: result.setCookieKeys,
                        transportError: result.transportError,
                        foregroundPollSeq: fgSeq
                    ),
                    level: logLevel,
                    category: "QrLogin"
                )

                ximalayaLifecycle.recordPollSuccess()
                subtleHint = nil
                isNetworkPaused = false

                switch result.status {
                case .waiting:
                    statusText = "请使用喜马拉雅 App 扫描二维码"
                    errorMessage = nil
                case .scanned:
                    statusText = "已扫码，请在喜马拉雅 App 上确认登录"
                    errorMessage = nil
                case .expired:
                    // 服务端明确返回 32000/32001：停留在明确过期态并提示手动刷新，绝不静默换码。
                    ximalayaLifecycle.markTerminal()
                    isLoading = false
                    isNetworkPaused = false
                    resumePollAction = nil
                    errorMessage = nil
                    isExpired = true
                    statusText = "喜马拉雅扫码：二维码已过期，请手动刷新"
                    if ximalayaLifecycle.wasBackgrounded {
                        subtleHint = "切回前台后旧二维码已失效，已保存到相册的旧图不可再用，请点击「刷新二维码」重新保存，或使用另一台设备扫码 / Cookie 登录"
                    } else {
                        subtleHint = "已保存到相册的旧二维码不可再用，请点击「刷新二维码」重新获取"
                    }
                    return
                case .failed(let reason):
                    ximalayaLifecycle.markTerminal()
                    isLoading = false
                    isNetworkPaused = false
                    resumePollAction = nil
                    isExpired = true
                    statusText = "喜马拉雅扫码：登录失败，请刷新二维码重试"
                    subtleHint = "已保存到相册的旧二维码不可再用，请重新获取二维码或改用 Cookie 登录"
                    errorMessage = reason.isEmpty ? nil : reason
                    return
                case .success(let cookieHeader, let token):
                    guard XimalayaQrSessionGuard.canCommit(
                        pollSessionToken: token,
                        activeSessionToken: activeXimalayaSessionToken
                    ) else {
                        isLoading = false
                        LogStore.shared.log("[platform=ximalaya][stage=poll] session token mismatch ignored", level: .warning, category: "QrLogin")
                        return
                    }
                    ximalayaLifecycle.markTerminal()
                    statusText = "登录成功，正在保存凭据并获取资料…"
                    await handleXimalayaSuccess(
                        cookieHeader: cookieHeader,
                        sessionToken: token,
                        generation: generation
                    )
                    return
                }
            } catch {
                guard !Task.isCancelled, generation == flowGeneration else { return }
                let now = Date()
                LogStore.shared.log(
                    XimalayaQrDiagnosticLog.format(
                        stage: "poll",
                        qrId: session.qrId,
                        createdAt: session.createdAt,
                        now: now,
                        wasBackgrounded: ximalayaLifecycle.wasBackgrounded,
                        backgroundDuration: ximalayaLifecycle.totalBackgroundDuration,
                        httpStatus: nil,
                        ret: nil,
                        msg: nil,
                        setCookieKeys: [],
                        transportError: XimalayaQrDiagnosticLog.transportErrorSummary(for: error),
                        foregroundPollSeq: fgSeq
                    ),
                    level: .warning,
                    category: "QrLogin"
                )
                // 切后台期间不累计错误，直接停止当前轮询等待回到前台恢复。
                guard ximalayaLifecycle.recordPollError(at: now) else { return }
                let streakExceeded = ximalayaLifecycle.consecutiveErrors >= Self.maxConsecutiveErrors
                    || now.timeIntervalSince(ximalayaLifecycle.firstErrorAt ?? now) >= Self.maxErrorStreakSeconds
                if streakExceeded {
                    statusText = "喜马拉雅扫码：网络不稳定，暂时无法获取登录状态"
                    subtleHint = "若已在手机上确认登录，可点击「继续等待」立即重试"
                    errorMessage = nil
                    isNetworkPaused = true
                    resumePollAction = {
                        ximalayaLifecycle.clearErrors()
                        isNetworkPaused = false
                        subtleHint = "喜马拉雅扫码：正在重新检查登录状态…"
                        pollTask?.cancel()
                        pollTask = Task {
                            await pollXimalayaLoop(
                                client: client,
                                session: session,
                                generation: generation,
                                immediateFirstPoll: true
                            )
                        }
                    }
                    return
                }
                if ximalayaLifecycle.consecutiveErrors >= 2 {
                    subtleHint = "喜马拉雅扫码：网络不稳定，正在重试"
                }
            }
        }
    }

    private func handleXimalayaSuccess(
        cookieHeader: String,
        sessionToken: UUID,
        generation: Int
    ) async {
        isLoading = true
        guard !Task.isCancelled,
              generation == flowGeneration,
              XimalayaQrSessionGuard.canCommit(
                  pollSessionToken: sessionToken,
                  activeSessionToken: activeXimalayaSessionToken
              ) else {
            isLoading = false
            return
        }
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            isLoading = false
            statusText = "登录未完成"
            errorMessage = "未获取到有效的喜马拉雅登录凭据，请刷新二维码重试。"
            isExpired = true
            return
        }
        guard PlatformCredentialStore.shared.saveCredential(cookieHeader, for: .ximalaya) else {
            isLoading = false
            statusText = "保存失败"
            errorMessage = "保存喜马拉雅凭据至 Keychain 失败。"
            return
        }
        PlatformProfileStorage.clear(for: .ximalaya)
        if let client = ximalayaQrClient {
            ximalayaQrClient = nil
            await client.invalidate()
        }

        do {
            let profile = try await XimalayaClient().getCurrentUser(cookie: cookieHeader)
            guard !Task.isCancelled, generation == flowGeneration else {
                isLoading = false
                return
            }
            PlatformProfileStorage.save(profile.asPlatformProfile, for: .ximalaya)
            let displayNick = profile.nickname.isEmpty ? "已登录" : profile.nickname
            let vipSuffix = profile.isVip ? " · VIP" : ""
            onComplete("已登录喜马拉雅（\(displayNick)\(vipSuffix)），凭据已保存至 Keychain。")
        } catch {
            guard !Task.isCancelled, generation == flowGeneration else {
                isLoading = false
                return
            }
            onComplete("已保存喜马拉雅凭据，资料同步失败：\(error.localizedDescription)")
        }
        isLoading = false
        guard !Task.isCancelled, generation == flowGeneration else { return }
        dismiss()
    }
}
