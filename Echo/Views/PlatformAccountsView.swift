import SwiftUI

/// 024 第三方平台登录与凭据 Keychain 管理页
@MainActor
struct PlatformAccountsView: View {
    @ObservedObject private var store = PlatformCredentialStore.shared

    @State private var editingPlatform: CredentialPlatform?
    @State private var draftCookie = ""
    @State private var cookieEditorError: String?
    @State private var isValidatingCookie = false
    @State private var overwriteCookieConfirmation = DestructiveConfirmationState<CredentialPlatform>()
    @State private var logoutTarget: CredentialPlatform?
    @State private var noticeMessage: String?
    @State private var pendingNoticeMessage: String?
    @State private var showingBiliQrLogin = false
    @State private var qrLoginPlatform: CredentialPlatform?
    @State private var profileRefreshToken = 0
    @State private var ximalayaHealth: XimalayaCredentialHealth = .unchecked

    var body: some View {
        let _ = profileRefreshToken
        List {
            Section {
                Text("手动粘贴各平台 Cookie 或凭据后，将加密保存至系统 Keychain（按平台分账号存储）。本页不回显明文；其中喜马拉雅粘贴前会自动校验登录态，其余平台保存状态标注为「未验证」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(CredentialPlatform.allCases) { platform in
                let meta = store.meta(for: platform)
                Section {
                    HStack(alignment: .center, spacing: 14) {
                        PlatformIconView(platform: platform)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(platform.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            Text(accountSubtitle(for: platform, meta: meta))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(authorizationDotColor(for: platform, meta: meta))
                                    .frame(width: 6, height: 6)
                                Text(authorizationStatusText(for: platform, meta: meta))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if platform == .ximalaya && meta.length > 0 {
                                    Text(ximalayaHealth.statusBadgeText)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(ximalayaHealthBadgeColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(ximalayaHealthBadgeColor)
                                }
                            }

                            if meta.length > 0, let savedAt = meta.savedAt {
                                Text("保存于 \(savedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Spacer(minLength: 8)

                        if meta.length > 0 {
                            accountAvatarView(for: platform)
                        }
                    }
                    .padding(.vertical, 4)

                    if platform == .bilibili {
                        Button {
                            showingBiliQrLogin = true
                        } label: {
                            Label(meta.length > 0 ? "重新登录" : "登录", systemImage: "qrcode.viewfinder")
                        }
                    } else {
                        Button {
                            qrLoginPlatform = platform
                        } label: {
                            Label(meta.length > 0 ? "重新扫码登录" : "扫码登录", systemImage: "qrcode.viewfinder")
                        }
                    }

                    Button {
                        draftCookie = ""
                        cookieEditorError = nil
                        isValidatingCookie = false
                        editingPlatform = platform
                    } label: {
                        Label(meta.length > 0 ? "更新 Cookie" : "粘贴 Cookie", systemImage: "doc.on.clipboard")
                    }

                    if platform == .ximalaya && meta.length > 0 {
                        Button {
                            Task { await checkXimalayaHealth() }
                        } label: {
                            HStack {
                                Label("检查登录状态", systemImage: "checkmark.shield")
                                Spacer()
                                if case .checking = ximalayaHealth {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(ximalayaHealth == .checking)

                        if case .expired(let reason) = ximalayaHealth {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Button {
                                    qrLoginPlatform = .ximalaya
                                } label: {
                                    Label("登录已失效，立即重新扫码", systemImage: "qrcode.viewfinder")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .padding(.vertical, 2)
                        } else if case .networkFailed(let reason) = ximalayaHealth {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    if meta.length > 0 {
                        Toggle("启用该平台凭据", isOn: Binding(
                            get: { meta.enabled },
                            set: { store.setEnabled($0, for: platform) }
                        ))

                        Button("退出并清理凭据与网页数据", role: .destructive) {
                            logoutTarget = platform
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("第三方平台登录")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            profileRefreshToken += 1
        }
        .sheet(item: $editingPlatform) { platform in
            NavigationStack {
                Form {
                    Section {
                        TextEditor(text: $draftCookie)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 140)
                            .disabled(isValidatingCookie)
                    } header: {
                        Text("粘贴 \(platform.displayName) Cookie / 凭据")
                    } footer: {
                        Text(platform == .ximalaya
                             ? "保存前会自动请求喜马拉雅接口校验登录状态并同步昵称与头像，无效凭据不会被保存。"
                             : "保存后仅在 Keychain 中保留密文，界面不回显明文内容。当前不执行在线有效性验证。")
                    }

                    if isValidatingCookie {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在验证喜马拉雅 Cookie…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let cookieEditorError {
                        Section {
                            Text(cookieEditorError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle(platform.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            overwriteCookieConfirmation.cancel()
                            cookieEditorError = nil
                            isValidatingCookie = false
                            editingPlatform = nil
                        }
                        .disabled(isValidatingCookie)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isValidatingCookie ? "验证中…" : "保存") {
                            let existingLength = store.meta(for: platform).length
                            if DestructiveActionPolicy.requiresCookieOverwriteConfirmation(
                                existingCredentialLength: existingLength
                            ) {
                                overwriteCookieConfirmation.request(platform)
                            } else {
                                handleCookieSave(for: platform)
                            }
                        }
                        .disabled(isValidatingCookie || draftCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .echoDestructiveConfirmation($overwriteCookieConfirmation) { target in
                    DestructiveConfirmationSpec(
                        title: "覆盖已有 \(target.displayName) Cookie？",
                        message: "将替换 Keychain 中已保存的凭据，并清除当前缓存的账号资料，原 Cookie 无法恢复。",
                        confirmTitle: "覆盖保存"
                    )
                } onConfirm: { target in
                    handleCookieSave(for: target)
                }
            }
        }
        .confirmationDialog(
            "确认退出并清理？",
            isPresented: Binding(
                get: { logoutTarget != nil },
                set: { if !$0 { logoutTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = logoutTarget {
                Button("删除 \(target.displayName) 凭据与网页缓存", role: .destructive) {
                    Task {
                        PlatformProfileStorage.clear(for: target)
                        await store.logout(platform: target)
                        if target == .ximalaya {
                            ximalayaHealth = .unchecked
                        }
                        noticeMessage = "已清理 \(target.displayName) 的 Keychain 凭据与对应域名网页数据。"
                    }
                    logoutTarget = nil
                }
            }
            Button("取消", role: .cancel) { logoutTarget = nil }
        } message: {
            Text("将移除 Keychain 中保存的凭据，并清理 WKWebsiteDataStore 中对应域名的 Cookie 与缓存。")
        }
        .alert("提示", isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("好", role: .cancel) { noticeMessage = nil }
        } message: {
            Text(noticeMessage ?? "")
        }
        .sheet(isPresented: $showingBiliQrLogin, onDismiss: {
            profileRefreshToken += 1
            if let pending = pendingNoticeMessage {
                pendingNoticeMessage = nil
                noticeMessage = pending
            }
        }) {
            BiliQrLoginSheet { message in
                pendingNoticeMessage = message
            }
        }
        .sheet(item: $qrLoginPlatform, onDismiss: {
            profileRefreshToken += 1
            if store.hasSavedCredential(for: .ximalaya),
               let nick = PlatformProfileStorage.nickname(for: .ximalaya), !nick.isEmpty {
                if case .expired = ximalayaHealth {
                    ximalayaHealth = .unchecked
                }
            }
            if let pending = pendingNoticeMessage {
                pendingNoticeMessage = nil
                noticeMessage = pending
            }
        }) { platform in
            PlatformQrLoginSheet(platform: platform) { message in
                pendingNoticeMessage = message
            }
        }
    }

    private var ximalayaHealthBadgeColor: Color {
        switch ximalayaHealth {
        case .unchecked, .checking: return .secondary
        case .valid: return .green
        case .expired: return .red
        case .networkFailed: return .orange
        }
    }

    private func handleCookieSave(for platform: CredentialPlatform) {
        if platform == .ximalaya {
            Task { await validateAndSaveXimalayaCookie() }
        } else {
            commitCookieSave(for: platform)
        }
    }

    private func validateAndSaveXimalayaCookie() async {
        let trimmed = draftCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cookieEditorError = "请先粘贴喜马拉雅 Cookie 内容。"
            return
        }
        isValidatingCookie = true
        cookieEditorError = nil
        let result: Result<XimalayaUserProfile, Error>
        do {
            let profile = try await XimalayaClient().getCurrentUser(cookie: trimmed)
            result = .success(profile)
        } catch {
            result = .failure(error)
        }
        isValidatingCookie = false

        let health = XimalayaCredentialHealth.evaluate(result: result)
        switch health {
        case .valid(let profile):
            guard store.saveCredential(trimmed, for: .ximalaya) else {
                cookieEditorError = "保存喜马拉雅凭据至 Keychain 失败，请重试。"
                return
            }
            PlatformProfileStorage.clear(for: .ximalaya)
            PlatformProfileStorage.save(profile.asPlatformProfile, for: .ximalaya)
            ximalayaHealth = .valid(profile)
            profileRefreshToken += 1
            let displayNick = profile.nickname.isEmpty ? "用户 \(profile.uid)" : profile.nickname
            let vipText = profile.isVip ? "（VIP 会员）" : ""
            noticeMessage = "已验证并保存喜马拉雅 Cookie：\(displayNick)\(vipText)。"
            draftCookie = ""
            cookieEditorError = nil
            editingPlatform = nil
        case .expired(let reason):
            cookieEditorError = "Cookie 无效或已失效：\(reason)（未保存）"
        case .networkFailed:
            cookieEditorError = "网络请求失败，无法校验 Cookie，请稍后重试（未保存）"
        case .unchecked, .checking:
            cookieEditorError = "校验未完成，请稍后重试（未保存）"
        }
    }

    private func checkXimalayaHealth() async {
        guard let cookie = store.loadCredentialIfEnabled(for: .ximalaya) else {
            let raw = KeychainStore.load(account: CredentialPlatform.ximalaya.keychainAccount)
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                ximalayaHealth = .expired("未找到已保存的喜马拉雅凭据，请重新登录")
                return
            }
            await runXimalayaHealthCheck(cookie: raw)
            return
        }
        await runXimalayaHealthCheck(cookie: cookie)
    }

    private func runXimalayaHealthCheck(cookie: String) async {
        ximalayaHealth = .checking
        let result: Result<XimalayaUserProfile, Error>
        do {
            let profile = try await XimalayaClient().getCurrentUser(cookie: cookie)
            result = .success(profile)
        } catch {
            result = .failure(error)
        }
        let evaluated = XimalayaCredentialHealth.evaluate(result: result)
        ximalayaHealth = evaluated
        if case .valid(let profile) = evaluated {
            PlatformProfileStorage.save(profile.asPlatformProfile, for: .ximalaya)
            profileRefreshToken += 1
        }
    }

    private func commitCookieSave(for platform: CredentialPlatform) {
        if store.saveCredential(draftCookie, for: platform) {
            PlatformProfileStorage.clear(for: platform)
            profileRefreshToken += 1
            noticeMessage = "已将 \(platform.displayName) 凭据保存至 Keychain（状态：未验证）。"
        } else {
            noticeMessage = "保存失败，请确认内容非空。"
        }
        draftCookie = ""
        editingPlatform = nil
    }

    private func accountSubtitle(for platform: CredentialPlatform, meta: PlatformCredentialMeta) -> String {
        guard meta.length > 0 else {
            return "扫码或粘贴 Cookie 登录"
        }
        if let savedNick = PlatformProfileStorage.nickname(for: platform) {
            return savedNick
        }
        return "已保存 \(meta.length) 字符"
    }

    private func authorizationStatusText(for platform: CredentialPlatform, meta: PlatformCredentialMeta) -> String {
        guard meta.length > 0 else {
            return "未保存授权"
        }
        return meta.enabled ? "已保存授权" : "已保存授权 · 已停用"
    }

    private func authorizationDotColor(for platform: CredentialPlatform, meta: PlatformCredentialMeta) -> Color {
        guard meta.length > 0 else {
            return Color.secondary.opacity(0.6)
        }
        return meta.enabled ? platform.brandColor : Color.orange
    }

    private func accountAvatarView(for platform: CredentialPlatform) -> some View {
        let avatarURL = PlatformProfileStorage.avatarURL(for: platform)
        return ZStack {
            Circle()
                .fill(Color(.tertiarySystemFill))
            Image(systemName: "person")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            if let avatarURL {
                CachedImage(url: avatarURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    Color.clear
                }
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(Circle())
        .accessibilityLabel("\(platform.displayName)头像")
    }
}

// MARK: - Bilibili QR Login Sheet

@MainActor
struct BiliQrLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onComplete: (String) -> Void

    @State private var client = BiliQrLoginClient()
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
    @State private var resumePollAction: (() -> Void)?
    @State private var overwriteConfirmation = DestructiveConfirmationState<CredentialPlatform>()
    @State private var overwriteConfirmed = false

    private static let maxConsecutiveErrors = 10
    private static let maxErrorStreakSeconds: TimeInterval = 30

    private static func pollDelayNanoseconds(consecutiveErrors: Int) -> UInt64 {
        switch consecutiveErrors {
        case ...1: return 2_000_000_000
        case 2: return 3_000_000_000
        default: return 5_000_000_000
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                PlatformQrLoginHeaderView(
                    platform: .bilibili,
                    subtitle: "使用哔哩哔哩 App 扫码"
                )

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
                        Text(QrAlbumScanHelper.sameDeviceHint(for: .bilibili))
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
            .navigationTitle("哔哩哔哩扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                startQrFlow()
            }
            .echoDestructiveConfirmation($overwriteConfirmation) { _ in
                DestructiveConfirmationSpec(
                    title: "覆盖已有哔哩哔哩凭据？",
                    message: "扫码登录成功后将覆盖当前保存的哔哩哔哩凭据与账号资料，旧凭据无法恢复。",
                    confirmTitle: "继续扫码登录"
                )
            } onConfirm: { _ in
                overwriteConfirmed = true
                startQrFlow()
            }
            .onDisappear {
                pollTask?.cancel()
                pollTask = nil
            }
        }
    }

    private func startQrFlow() {
        // 已有凭据时扫码成功将覆盖 Keychain，未确认前任何入口都不启动流程。
        if !overwriteConfirmed,
           DestructiveActionPolicy.requiresCookieOverwriteConfirmation(
               existingCredentialLength: PlatformCredentialStore.shared.meta(for: .bilibili).length
           ) {
            statusText = "已有登录凭据，确认后开始扫码"
            overwriteConfirmation.request(.bilibili)
            return
        }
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
            await client.reset()
            let session: BiliQrLoginSession
            do {
                session = try await client.createSession()
            } catch {
                guard !Task.isCancelled else { return }
                LogStore.shared.log(
                    "[platform=bilibili][stage=create] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                isLoading = false
                statusText = "哔哩哔哩扫码：获取二维码失败"
                errorMessage = "哔哩哔哩扫码：获取二维码失败，请刷新重试"
                return
            }

            guard !Task.isCancelled else { return }
            qrImage = BiliQrCodeGenerator.image(from: session.qrContent)
            isLoading = false
            statusText = "请使用哔哩哔哩 App 扫描二维码"

            let deadline = Date().addingTimeInterval(180)
            await pollBiliLoop(session: session, deadline: deadline)
        }
    }

    private func saveCurrentQr(_ image: UIImage) {
        guard !isSavingQr else { return }
        isSavingQr = true
        saveQrResult = nil
        Task {
            let result = await QrPhotoSaver.saveToAlbum(image, platform: .bilibili)
            isSavingQr = false
            saveQrResult = result
        }
    }

    private func pollBiliLoop(session: BiliQrLoginSession, deadline: Date) async {
        var consecutiveErrors = 0
        var firstErrorAt: Date?

        while !Task.isCancelled {
            let delay = Self.pollDelayNanoseconds(consecutiveErrors: consecutiveErrors)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }

            if Date() >= deadline {
                statusText = "哔哩哔哩扫码：二维码已过期，请刷新"
                subtleHint = nil
                errorMessage = nil
                isNetworkPaused = false
                isExpired = true
                return
            }

            do {
                let result = try await client.checkLogin(session: session)
                guard !Task.isCancelled else { return }
                consecutiveErrors = 0
                firstErrorAt = nil
                subtleHint = nil
                isNetworkPaused = false

                switch result.code {
                case 86101:
                    statusText = "请使用哔哩哔哩 App 扫描二维码"
                    errorMessage = nil
                case 86090:
                    statusText = "已扫码，请在手机上确认登录"
                    errorMessage = nil
                case 86038:
                    statusText = "哔哩哔哩扫码：二维码已过期，请刷新"
                    errorMessage = nil
                    isExpired = true
                    return
                case 0:
                    statusText = "登录成功，正在保存凭据并获取资料…"
                    await handleLoginSuccess(cookieHeader: result.cookieHeader)
                    return
                default:
                    LogStore.shared.log(
                        "哔哩哔哩扫码轮询返回未知状态码 code=\(result.code)",
                        level: .warning,
                        category: "QrLogin"
                    )
                    errorMessage = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                consecutiveErrors += 1
                let now = Date()
                if firstErrorAt == nil { firstErrorAt = now }
                LogStore.shared.log(
                    "[platform=bilibili][stage=poll] attempt=\(consecutiveErrors) \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                let streakExceeded = consecutiveErrors >= Self.maxConsecutiveErrors
                    || now.timeIntervalSince(firstErrorAt ?? now) >= Self.maxErrorStreakSeconds
                if streakExceeded {
                    if now >= deadline {
                        statusText = "哔哩哔哩扫码：二维码已过期，请刷新"
                        subtleHint = nil
                        isExpired = true
                    } else {
                        statusText = "哔哩哔哩扫码：网络不稳定，暂时无法获取登录状态"
                        subtleHint = "若已在手机上确认登录，可点击「继续等待」重试"
                        errorMessage = nil
                        isNetworkPaused = true
                        resumePollAction = {
                            isNetworkPaused = false
                            subtleHint = "哔哩哔哩扫码：网络不稳定，正在重试"
                            pollTask?.cancel()
                            pollTask = Task {
                                await pollBiliLoop(session: session, deadline: deadline)
                            }
                        }
                    }
                    return
                }
                if consecutiveErrors >= 2 {
                    subtleHint = "哔哩哔哩扫码：网络不稳定，正在重试"
                }
            }
        }
    }

    private func handleLoginSuccess(cookieHeader: String) async {
        guard !cookieHeader.isEmpty else {
            errorMessage = "未获取到有效的哔哩哔哩 Cookie，请刷新二维码重试。"
            statusText = "登录未完成"
            isExpired = true
            return
        }
        guard PlatformCredentialStore.shared.saveCredential(cookieHeader, for: .bilibili) else {
            errorMessage = "保存哔哩哔哩凭据至 Keychain 失败。"
            statusText = "保存失败"
            return
        }
        BiliProfileStorage.clear()

        do {
            let profile = try await BiliAccountAPI.fetchNavProfile(cookie: cookieHeader)
            BiliProfileStorage.save(profile)
            onComplete("已登录哔哩哔哩（\(profile.uname)），凭据已保存至 Keychain。")
        } catch {
            onComplete("已保存哔哩哔哩凭据，但获取账号资料失败：\(error.localizedDescription)")
        }
        dismiss()
    }
}
