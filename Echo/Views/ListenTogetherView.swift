import SwiftUI
import UIKit

enum ListenTogetherTab: String, CaseIterable, Identifiable {
    case cloud = "云端"
    case lan = "局域网"

    var id: String { rawValue }
}

@MainActor
struct ListenTogetherCard<Content: View>: View {
    let useSheetMaterial: Bool
    let contentSpacing: CGFloat
    let contentPadding: CGFloat
    @ViewBuilder let content: () -> Content

    init(
        useSheetMaterial: Bool = false,
        contentSpacing: CGFloat = 12,
        contentPadding: CGFloat = 16,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.useSheetMaterial = useSheetMaterial
        self.contentSpacing = contentSpacing
        self.contentPadding = contentPadding
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: contentSpacing) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(contentPadding)
        .background {
            if useSheetMaterial {
                PlayerSheetCard().clipShape(shape)
            } else {
                shape.fill(EchoSurfaceTokens.level1)
            }
        }
        .echoAccessibilityStroke(in: shape)
    }
}

/// 一起听主按钮样式：深色高对比底 + 纯白文字与图标，脱离 `.borderedProminent` 在弹窗语义重置下的前景色透传问题。
struct ListenTogetherPrimaryButtonStyle: ButtonStyle {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let bg = ThemeColorHelper.darkPlayAllBackground(accent: theme.accentColor)
        configuration.label
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(bg, in: shape)
            .overlay {
                if colorScheme == .dark {
                    shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                }
            }
            .echoAccessibilityStroke(in: shape)
            .contentShape(shape)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.84 : 1.0))
    }
}

@MainActor
struct ListenTogetherView: View {
    var fromPlayer: Bool = false

    @ObservedObject private var manager = ListenTogetherManager.shared
    @ObservedObject private var lanManager = LanListenTogetherManager.shared

    @State private var selectedTab: ListenTogetherTab = .cloud
    @State private var showJoinSection = false
    @State private var input = ""
    @State private var secret = ""
    @State private var clipboardMatchedRaw: String?
    @State private var isQueueExpanded = false

    private var invite: ListenTogetherInvite? {
        ListenTogetherInviteParser.parse(rawText: input)
    }

    private var isCustomServer: Bool {
        manager.serverPreset == .custom
    }

    private struct LeaveCloudRoomTarget: Equatable {
        let roomId: String
        let isHost: Bool
    }

    @State private var leaveCloudRoomConfirmation = DestructiveConfirmationState<LeaveCloudRoomTarget>()

    var body: some View {
        VStack(spacing: 0) {
            Picker("一起听模式", selection: $selectedTab) {
                ForEach(ListenTogetherTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if selectedTab == .cloud {
                        cloudTabContent
                    } else {
                        LanListenTogetherPanel(
                            useSheetMaterial: fromPlayer,
                            cloudInRoom: manager.isInRoom
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .playingSongLocator(target: queueTarget)
        }
        .background {
            if !fromPlayer {
                EchoSurfaceTokens.level0.ignoresSafeArea()
            }
        }
        .navigationTitle("一起听")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ListenTogetherSettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("一起听设置")
            }
        }
        .onAppear {
            syncActiveTabOnAppear()
            if !manager.isInRoom {
                detectClipboardInvite(expandOnMatch: true)
            }
        }
        .onChange(of: manager.isInRoom) { _, inRoom in
            if inRoom {
                selectedTab = .cloud
            }
        }
        .onChange(of: lanManager.phase) { _, phase in
            if phase != .idle {
                selectedTab = .lan
            }
        }
        .echoDestructiveConfirmation($leaveCloudRoomConfirmation) { target in
            DestructiveConfirmationSpec(
                title: target.isHost ? "退出云端一起听房间？" : "离开云端一起听房间？",
                message: target.isHost
                    ? "将断开与云端房间 \(target.roomId) 的连接，停止向其他成员同步播放进度。"
                    : "将离开云端房间 \(target.roomId) 并恢复为本机独立播放。",
                confirmTitle: "退出房间"
            )
        } onConfirm: { _ in
            Task { await manager.leaveRoom() }
        }
    }

    private var queueTarget: SongListRowID? {
        guard selectedTab == .cloud, isQueueExpanded, let state = manager.roomState,
              state.queue.indices.contains(state.currentIndex),
              let track = state.track, state.queue[state.currentIndex].id == track.id else { return nil }
        return SongListRowID(index: state.currentIndex, songID: track.id)
    }

    // MARK: - Cloud Tab

    @ViewBuilder
    private var cloudTabContent: some View {
        if let state = manager.roomState {
            cloudStatusBanners
            cloudRoomContent(state)
        } else {
            cloudLobbyContent
        }
    }

    @ViewBuilder
    private var cloudLobbyContent: some View {
        cloudNicknameCard
        cloudStatusBanners
        if lanManager.active {
            cloudMutualExclusionBanner
        }
        cloudActionsCard
        cloudHostOptionsCard(title: "房主预设开关")
    }

    private var cloudNicknameCard: some View {
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack {
                Label("我的昵称", systemImage: "person.crop.circle")
                    .font(.headline)
                Spacer()
                Text(manager.serverPreset.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(EchoSurfaceTokens.level2, in: Capsule())
            }

            TextField("输入昵称", text: $manager.nickname)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .disabled(manager.isBusy)

            Text("服务器与身份设置可在右上角设置页修改。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cloudStatusBanners: some View {
        if manager.isBusy {
            ListenTogetherCard(useSheetMaterial: fromPlayer) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在连接云端服务器…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }

        if let error = manager.errorMessage {
            ListenTogetherCard(useSheetMaterial: fromPlayer) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        if isCustomServer && !manager.isInRoom && !lanManager.active && !manager.isBusy {
                            Button {
                                switchToDefaultServer()
                            } label: {
                                Label("切回默认服务器", systemImage: "arrow.uturn.backward.circle")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(.orange)
                        }
                    }
                }
            }
        } else if let status = manager.statusMessage {
            ListenTogetherCard(useSheetMaterial: fromPlayer) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.tint)
                        .padding(.top, 2)
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var cloudMutualExclusionBanner: some View {
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .padding(.top, 2)
                Text("当前正在局域网一起听房间中，请先退出或解散局域网房间后再创建或加入云端房间。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var cloudActionsCard: some View {
        let blocked = manager.isBusy || lanManager.active
        return ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack(spacing: 12) {
                Button {
                    Task { await manager.createRoom() }
                } label: {
                    Label("创建房间", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(ListenTogetherPrimaryButtonStyle())
                .disabled(blocked)

                Button {
                    withAnimation(.snappy) {
                        showJoinSection.toggle()
                    }
                    if showJoinSection {
                        detectClipboardInvite(expandOnMatch: true)
                    }
                } label: {
                    Label("加入房间", systemImage: showJoinSection ? "chevron.up.circle" : "person.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(lanManager.active)
            }

            Text("请先播放一首在线歌曲。创建时将同步当前播放队列。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if showJoinSection {
                Divider()
                cloudJoinInputSection(blocked: blocked)
            }
        }
    }

    @ViewBuilder
    private func cloudJoinInputSection(blocked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("房间号或邀请链接")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button {
                    pasteInviteFromClipboard()
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .disabled(blocked)
            }

            TextField("房间号或完整邀请链接", text: $input, axis: .vertical)
                .lineLimit(1...3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .disabled(blocked)

            if let invite {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "link.badge.plus")
                            .foregroundStyle(.tint)
                        Text(clipboardMatchedRaw == input ? "已从剪贴板识别邀请" : "已解析邀请链接")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                    Text("邀请人：\(invite.inviterNickname ?? "好友") · 房间号：\(invite.roomId)")
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Text("服务器：\(invite.baseUrl ?? manager.effectiveBaseURL)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                SecureField("邀请密钥（首次加入需要）", text: $secret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .disabled(blocked)
            }

            let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
            Button {
                let targetRoom = invite?.roomId ?? trimmedInput
                // 邀请已解析时只用邀请自身密钥，隐藏的手填密钥不得发给邀请的服务器。
                let targetSecret = invite != nil ? invite?.joinSecret : (secret.isEmpty ? nil : secret)
                let targetBaseURL = invite?.baseUrl
                Task {
                    await manager.joinRoom(
                        roomId: targetRoom,
                        joinSecret: targetSecret,
                        overrideBaseUrl: targetBaseURL
                    )
                }
            } label: {
                Label("确认加入房间", systemImage: "arrow.right.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(ListenTogetherPrimaryButtonStyle())
            .disabled(trimmedInput.isEmpty || blocked)
        }
    }

    private func cloudHostOptionsCard(title: String) -> some View {
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            Label(title, systemImage: "slider.horizontal.3")
                .font(.headline)

            VStack(spacing: 10) {
                Toggle("允许成员控制", isOn: $manager.allowMemberControl)
                Divider()
                Toggle("下发音频链接", isOn: $manager.shareAudioLinks)
                Divider()
                Toggle("成员进出自动暂停", isOn: $manager.autoPauseOnJoinOrLeave)
            }
            .disabled(manager.isBusy)
            .onChange(of: [manager.allowMemberControl, manager.shareAudioLinks, manager.autoPauseOnJoinOrLeave]) {
                manager.updateSettings()
            }

            Text("开启下发后，服务器和房间成员可获取当前音频直链，链接可能带有临时访问凭据。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Cloud In-Room

    @ViewBuilder
    private func cloudRoomContent(_ state: LTWRoomState) -> some View {
        // 1. 房间概览卡（房号点按复制/角色/连接状态）
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack(alignment: .center) {
                Button {
                    copy(state.roomId)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("房间号（点击复制）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label(state.roomId, systemImage: "doc.on.doc")
                            .font(.title2.monospaced().bold())
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    Text(manager.isHost ? "房主" : "听众")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(EchoSurfaceTokens.level2, in: Capsule())

                    Label(
                        manager.wsConnected ? "已连接" : "重连中",
                        systemImage: manager.wsConnected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(manager.wsConnected ? Color.green : Color.orange)
                }
            }

            Text(manager.effectiveBaseURL)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        // 2. 刷新同步 + 退出
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack(spacing: 12) {
                Button {
                    Task { await manager.refreshRoomState(forceFollow: true) }
                } label: {
                    Label("立即同步", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(ListenTogetherPrimaryButtonStyle())
                .disabled(manager.isBusy)

                Button(role: .destructive) {
                    leaveCloudRoomConfirmation.request(
                        LeaveCloudRoomTarget(roomId: state.roomId, isHost: manager.isHost)
                    )
                } label: {
                    Label("退出房间", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .disabled(manager.isBusy)
            }
        }

        // 3. 复制 / 分享邀请
        if let url = manager.inviteURL {
            ListenTogetherCard(useSheetMaterial: fromPlayer) {
                Label("邀请好友", systemImage: "person.2.wave.2")
                    .font(.headline)

                HStack(spacing: 12) {
                    Button {
                        copy(url.absoluteString)
                    } label: {
                        Label("复制邀请链接", systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)

                    ShareLink(item: url) {
                        Label("分享邀请", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }

        // 4. 房主三开关（仅房主）
        if manager.isHost {
            cloudHostOptionsCard(title: "房主设置")
        }

        // 5. 当前播放
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            HStack {
                Label("当前播放", systemImage: "music.note")
                    .font(.headline)
                Spacer()
                Text(state.playback.state == "playing" ? "播放中" : "已暂停")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(EchoSurfaceTokens.level2, in: Capsule())
            }

            if let track = state.track {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("暂无正在播放的歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }

        // 6. 成员列表
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            Label("房间成员 · \(state.members.count)", systemImage: "person.2")
                .font(.headline)

            if state.members.isEmpty {
                Text("暂无成员")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(state.members) { member in
                        HStack {
                            Text(member.nickname)
                                .font(.subheadline)
                            if member.userUuid == manager.userUuid {
                                Text("我")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(EchoSurfaceTokens.level2, in: Capsule())
                            }
                            Spacer()
                            Text(member.role == "controller" ? "房主" : "听众")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if member.id != state.members.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }

        // 7. 队列折叠卡（DisclosureGroup）
        ListenTogetherCard(useSheetMaterial: fromPlayer) {
            DisclosureGroup(isExpanded: $isQueueExpanded) {
                if state.queue.isEmpty {
                    Text("当前队列为空")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(songRows(state.queue, id: \.id)) { entry in
                            let index = entry.id.index
                            let song = entry.item
                            HStack(spacing: 8) {
                                if index == state.currentIndex {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.caption)
                                        .foregroundStyle(.tint)
                                } else {
                                    Text("\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 18, alignment: .trailing)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.name)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(song.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .id(entry.id)
                            if index != state.queue.indices.last {
                                Divider()
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            } label: {
                Label("播放队列 · \(state.queue.count)", systemImage: "list.bullet")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
    }

    // MARK: - Helpers

    private func syncActiveTabOnAppear() {
        if manager.isInRoom {
            selectedTab = .cloud
        } else if lanManager.active {
            selectedTab = .lan
        }
    }

    private func detectClipboardInvite(expandOnMatch: Bool) {
        guard let raw = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              ListenTogetherInviteParser.parse(rawText: raw) != nil else {
            return
        }
        let currentTrimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentTrimmed.isEmpty || clipboardMatchedRaw == input {
            input = raw
            clipboardMatchedRaw = raw
            if expandOnMatch {
                showJoinSection = true
            }
        }
    }

    private func pasteInviteFromClipboard() {
        guard let raw = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            manager.statusMessage = "剪贴板为空"
            return
        }
        input = raw
        if ListenTogetherInviteParser.parse(rawText: raw) != nil {
            clipboardMatchedRaw = raw
        } else {
            clipboardMatchedRaw = nil
        }
    }

    private func switchToDefaultServer() {
        // 清除带自定义服务器地址的旧邀请，避免切回后重试仍请求原自定义服务器。
        if invite?.baseUrl != nil {
            input = ""
            clipboardMatchedRaw = nil
        }
        manager.serverPreset = .defaultServer
        manager.errorMessage = nil
        manager.statusMessage = "已切回默认服务器（\(ListenTogetherServerPreset.defaultServerURL)），请重新操作。"
    }

    private func copy(_ value: String) {
        UIPasteboard.general.string = value
        manager.statusMessage = "已复制到剪贴板"
    }
}
