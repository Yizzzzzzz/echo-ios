import SwiftUI
import UIKit

// MARK: - LAN Listen Together Panel UI
// 绑定真实核心 LanListenTogetherManager（Echo/Player/LanListenTogetherManager.swift，
// 接口契约见 docs/lan-api.md）。页面草稿仅为复制提示与音量滑杆拖动态。

@MainActor
struct LanListenTogetherPanel: View {
    var useSheetMaterial: Bool = false
    var cloudInRoom: Bool = false

    @ObservedObject private var manager = LanListenTogetherManager.shared

    @State private var manualAddress = ""
    @State private var isManualExpanded = false
    @State private var isPermissionsExpanded = false
    @State private var isAdvancedExpanded = false
    @State private var showLeaveConfirm = false
    @State private var statusMessage: String?
    /// 音量滑杆拖动态（成员 clientId -> 值；房间音量单独一份），松手才下发，避免连续刷网络。
    @State private var memberVolumeDrafts: [String: Double] = [:]
    @State private var roomVolumeDraft: Double?

    private let nudgeSteps: [Int] = [-100, -50, -10, 10, 50, 100]

    private var members: [LanMember] { manager.room?.members ?? [] }
    private var isBusy: Bool {
        manager.phase == .connecting || manager.phase == .syncing || manager.phase == .reconnecting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusBanners

            if manager.active {
                inRoomContent
            } else {
                lobbyContent
            }
        }
        .onAppear {
            manager.startScanning()
        }
        .onDisappear {
            // 离页只停扫描，不停活跃会话（stopScanning 保留房主广播与连接）
            manager.stopScanning()
        }
        .onChange(of: manager.phase) { _, phase in
            // 会话结束/断线时清音量草稿，避免旧草稿遮蔽真实音量。
            if phase == .idle || phase == .reconnecting {
                memberVolumeDrafts = [:]
                roomVolumeDraft = nil
            }
        }
        .confirmationDialog(
            manager.hosting ? "确认解散局域网房间？" : "确认退出局域网房间？",
            isPresented: $showLeaveConfirm,
            titleVisibility: .visible
        ) {
            if manager.hosting {
                Button("解散房间", role: .destructive) {
                    manager.destroyRoom()
                }
            } else {
                Button("退出房间", role: .destructive) {
                    manager.leave()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(manager.hosting
                 ? "解散后所有已连接成员将断开局域网同步播放。"
                 : "退出后将停止与房主的局域网同步播放，并恢复进入房间前的队列。")
        }
    }

    // MARK: - Status & Mutual Exclusion Banners

    @ViewBuilder
    private var statusBanners: some View {
        if isBusy {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(manager.phase == .reconnecting ? "连接中断，正在重连局域网房间…" : "正在连接局域网房间…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }

        if let error = manager.errorMessage {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 2)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Spacer()
                    Button {
                        manager.clearError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("关闭错误提示")
                }
            }
        } else if let status = statusMessage {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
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

        if let warning = manager.backgroundWarning {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "moon.zzz.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text(warning)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }

        if cloudInRoom && !manager.active {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text("当前正在云端一起听房间中，请先退出云端房间后再创建或加入局域网房间。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Lobby

    @ViewBuilder
    private var lobbyContent: some View {
        let actionBlocked = manager.active || cloudInRoom

        // 1. 简介卡
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            Label("局域网一起听", systemImage: "wifi")
                .font(.headline)
            Text("同一 Wi-Fi 或个人热点下直连同步播放，无需云端服务器；支持毫秒级进度微调与 App 内独立音量增益。创建房间将使用当前播放队列与歌曲。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        // 2. 设备名输入 + 创建局域网房间
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            Label("本机设备", systemImage: "iphone")
                .font(.headline)

            TextField("设备名称", text: $manager.deviceName)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                statusMessage = nil
                manager.createRoom()
            } label: {
                Label("创建局域网房间", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(actionBlocked)
        }

        // 3. 附近房间列表
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            HStack {
                Label("附近房间", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                if manager.scanning {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("扫描中")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    manager.stopScanning()
                    manager.startScanning()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("重新扫描附近房间")
            }

            if manager.nearby.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("暂未发现附近的局域网房间")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("请确保设备处于同一 Wi-Fi 或个人热点下，并已授予 Echo「本地网络」权限（系统设置 → Echo → 本地网络）。若公共 Wi-Fi 开启了 AP 隔离导致互相不可见，请改用手机热点或展开下方手动地址连接。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    ForEach(manager.nearby) { room in
                        Button {
                            statusMessage = nil
                            manager.join(room)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "hifispeaker.2.fill")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(room.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(room.address.authority)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("加入")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                            .padding(10)
                            .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(actionBlocked)
                    }
                }
            }
        }

        // 4. 手动地址折叠卡
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            DisclosureGroup(isExpanded: $isManualExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("IP:端口（例如 192.168.1.10:48520）", text: $manualAddress)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(EchoSurfaceTokens.level2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .disabled(actionBlocked)

                    let trimmed = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button {
                        statusMessage = nil
                        manager.join(address: trimmed)
                    } label: {
                        Label("通过地址加入", systemImage: "arrow.right.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty || actionBlocked)
                }
                .padding(.top, 10)
            } label: {
                Label("手动输入地址加入", systemImage: "network")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
    }

    // MARK: - In Room

    @ViewBuilder
    private var inRoomContent: some View {
        // 1. 房间与播放主卡
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(roomTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                    Text("就绪成员：\(manager.readyCount) / \(members.count) · 输出就绪：\(manager.outputReadyCount) / \(members.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    Text(manager.hosting ? "房主" : "听众")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(EchoSurfaceTokens.level2, in: Capsule())

                    Label(phaseDisplayName, systemImage: connectionIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(connectionColor)
                }
            }

            if let trackTitle {
                Label(trackTitle, systemImage: "music.note")
                    .font(.subheadline)
                    .lineLimit(1)
            }

            if manager.preparing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("全房准备同步播放中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if manager.totalBytes > 0 || manager.receivedBytes > 0 {
                let progress = manager.totalBytes > 0
                    ? min(1, Double(manager.receivedBytes) / Double(manager.totalBytes))
                    : nil
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("音频传输")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(transferText(progress: progress))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    manager.togglePlayPause()
                } label: {
                    Label(
                        manager.playing ? "暂停" : "播放",
                        systemImage: manager.playing ? "pause.fill" : "play.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!manager.canPlayPause)

                Button {
                    manager.sync()
                } label: {
                    Label("立即同步", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(!manager.synced)
            }

            if !manager.hosting && manager.synced && !manager.canPlayPause {
                Text("房主未开启成员播放控制")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        // 2. 成员设备列表（每成员 App 内音量滑杆）
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            VStack(alignment: .leading, spacing: 2) {
                Label("成员设备 · \(members.count)", systemImage: "person.2")
                    .font(.headline)
                Text("滑杆调节对应设备 App 内增益，不改变系统音量；无权限的成员不可调")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if members.isEmpty {
                Text(manager.synced ? "暂无在线成员" : "正在获取成员列表…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 12) {
                    ForEach(members) { member in
                        memberRow(member)

                        if member.id != members.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }

        // 3. 房间音量滑杆
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            HStack {
                Label("房间音量", systemImage: "speaker.wave.2")
                    .font(.headline)
                Spacer()
                Text("\(Int(round(roomVolumeValue * 100)))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: Binding(
                    get: { roomVolumeValue },
                    set: { roomVolumeDraft = $0 }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    guard !editing, let draft = roomVolumeDraft else { return }
                    manager.setVolume(Float(draft))
                    roomVolumeDraft = nil
                }
            )
            .disabled(!manager.canSetVolume)

            Text(manager.canSetVolume
                 ? "把全部成员设备 App 内增益设为同一值，不影响系统音量。"
                 : "房主未开启成员音量权限，仅可调节上方自己的设备。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        // 4. 权限折叠卡（仅房主，真实三权限）
        if manager.hosting {
            ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
                DisclosureGroup(isExpanded: $isPermissionsExpanded) {
                    VStack(spacing: 10) {
                        Toggle(
                            "允许成员播放 / 暂停",
                            isOn: permissionBinding(\.playPause)
                        )
                        Divider()
                        Toggle(
                            "允许成员切歌 / 跳转 / 编辑队列",
                            isOn: permissionBinding(\.seek)
                        )
                        Divider()
                        Toggle(
                            "允许成员调节房间音量",
                            isOn: permissionBinding(\.volume)
                        )
                        Text("成员离开房间时全房会自动暂停。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 10)
                    .disabled(!manager.synced)
                } label: {
                    Label("房间权限", systemImage: "lock.shield")
                        .font(.headline)
                        .foregroundStyle(.primary)
                }
            }
        }

        // 5. 高级折叠卡（nudge / RTT / 房间地址 / 传输量）
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            DisclosureGroup(isExpanded: $isAdvancedExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("同步微调 (Nudge)")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(nudgeDisplayText)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.tint)
                    }

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        spacing: 8
                    ) {
                        ForEach(nudgeSteps, id: \.self) { step in
                            Button {
                                manager.nudge(step)
                            } label: {
                                Text(step > 0 ? "+\(step)ms" : "\(step)ms")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if manager.nudgeMs != 0 {
                        Button("重置偏移为 0 ms") {
                            manager.nudge(-manager.nudgeMs)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }

                    Text("正数提前、负数推迟本机播放；播放中调整可能触发全房重新准备。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    VStack(spacing: 8) {
                        HStack {
                            Text("往返延迟 (RTT)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(manager.hosting ? "本机（房主）" : "\(Int(manager.rttMs.rounded())) ms")
                                .font(.caption.monospacedDigit())
                        }

                        HStack {
                            Text("房间地址")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let authority = manager.address?.authority {
                                Button {
                                    UIPasteboard.general.string = authority
                                    statusMessage = "已复制局域网房间地址"
                                } label: {
                                    Label(authority, systemImage: "doc.on.doc")
                                        .font(.caption.monospaced())
                                }
                                .buttonStyle(.borderless)
                            } else {
                                Text(manager.hosting ? "监听就绪后显示" : "—")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack {
                            Text(manager.hosting ? "累计发送量" : "累计接收量")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(byteText(manager.hosting ? manager.sentBytes : manager.receivedBytes))
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
                .padding(.top, 10)
            } label: {
                Label("高级同步与诊断", systemImage: "wrench.and.screwdriver")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }

        // 6. 退出 / 解散按钮（重连中也可退出取消重连）
        ListenTogetherCard(useSheetMaterial: useSheetMaterial) {
            Button(role: .destructive) {
                showLeaveConfirm = true
            } label: {
                Label(
                    manager.hosting ? "解散房间" : "退出房间",
                    systemImage: manager.hosting ? "xmark.octagon" : "rectangle.portrait.and.arrow.right"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private func memberRow(_ member: LanMember) -> some View {
        let isSelf = member.clientId == manager.selfID
        let value = min(1, max(0, memberVolumeDrafts[member.id] ?? Double(member.volume)))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(member.username.isEmpty ? "未命名设备" : member.username)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if isSelf {
                    Text("本机")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(EchoSurfaceTokens.level2, in: Capsule())
                }
                Spacer()
                Text(member.isAdmin ? "房主" : "听众")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(
                    member.outputReady ? "输出就绪" : (member.ready ? "已装载" : "缓冲中"),
                    systemImage: member.outputReady ? "checkmark.circle.fill" : "clock"
                )
                .font(.caption)
                .foregroundStyle(member.outputReady ? Color.green : Color.orange)
            }

            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { value },
                        set: { memberVolumeDrafts[member.id] = $0 }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        guard !editing, let draft = memberVolumeDrafts[member.id] else { return }
                        manager.setVolume(Float(draft), member: member.clientId)
                        memberVolumeDrafts[member.id] = nil
                    }
                )
                .disabled(!manager.canSetVolume(for: member))
                Text("\(Int(round(value * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }

    // MARK: - Helpers

    private var roomTitle: String {
        if let name = manager.room?.name, !name.isEmpty { return name }
        return manager.hosting ? "我的局域网房间" : "局域网房间"
    }

    private var trackTitle: String? {
        if let track = manager.room?.playback.track, !track.name.isEmpty {
            return track.artist.isEmpty ? track.name : "\(track.name) · \(track.artist)"
        }
        if let presentation = manager.presentation, !presentation.name.isEmpty {
            return presentation.artist.isEmpty ? presentation.name : "\(presentation.name) · \(presentation.artist)"
        }
        return nil
    }

    private var roomVolumeValue: Double {
        min(1, max(0, roomVolumeDraft ?? Double(manager.room?.volume ?? 1)))
    }

    private func permissionBinding(_ keyPath: WritableKeyPath<LanPermissions, Bool>) -> Binding<Bool> {
        Binding(
            get: { manager.room?.permissions[keyPath: keyPath] ?? false },
            set: { newValue in
                var permissions = manager.room?.permissions ?? LanPermissions()
                permissions[keyPath: keyPath] = newValue
                manager.setPermissions(permissions)
            }
        )
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func transferText(progress: Double?) -> String {
        if let progress {
            return "\(Int(round(progress * 100)))% · \(byteText(manager.receivedBytes)) / \(byteText(manager.totalBytes))"
        }
        return byteText(manager.receivedBytes)
    }

    private var nudgeDisplayText: String {
        if manager.nudgeMs == 0 { return "0 ms" }
        return manager.nudgeMs > 0 ? "+\(manager.nudgeMs) ms" : "\(manager.nudgeMs) ms"
    }

    private var phaseDisplayName: String {
        switch manager.phase {
        case .idle: return "未连接"
        case .connecting: return "连接中"
        case .syncing: return "对时中"
        case .connected: return "已连接"
        case .reconnecting: return "重连中"
        }
    }

    private var connectionIcon: String {
        switch manager.phase {
        case .connected: return "checkmark.circle.fill"
        case .connecting, .syncing, .reconnecting: return "arrow.triangle.2.circlepath"
        case .idle: return "wifi.slash"
        }
    }

    private var connectionColor: Color {
        switch manager.phase {
        case .connected: return .green
        case .connecting, .syncing, .reconnecting: return .orange
        case .idle: return .secondary
        }
    }
}
