import SwiftUI
import UIKit

// MARK: - LAN Listen Together Panel UI
// 绑定真实核心 LanListenTogetherManager（Echo/Player/LanListenTogetherManager.swift，
// 接口契约见 docs/lan-api.md）。

@MainActor
private struct LanCollapsibleCard<Content: View>: View {
    let title: String
    let systemImage: String
    let useSheetMaterial: Bool
    var contentSpacing: CGFloat = 12
    var contentPadding: CGFloat = 16
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: contentSpacing,
            contentPadding: contentPadding
        ) {
            Button {
                withAnimation(.snappy(duration: 0.24)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Label(title, systemImage: systemImage)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isExpanded ? "已展开" : "已收起")

            if isExpanded {
                content()
            }
        }
    }
}

@MainActor
private struct LanVolumeSliderRow: View {
    let value: Float
    let enabled: Bool
    let accessibilityLabel: String
    let onChange: (Float) -> Void
    /// 第二参为 true 表示防抖兜底提交，false 表示松手或步进直接提交
    let onCommit: (Float, Bool) -> Void

    @State private var isEditing = false
    @State private var localValue: Double = 1
    @State private var debounceTask: Task<Void, Never>?

    private let step: Float = 0.1

    private var displayedValue: Double {
        isEditing ? localValue : Double(min(1, max(0, value)))
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                adjust(by: -step)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.body)
                    .foregroundStyle(enabled && displayedValue > 0.001 ? Color.accentColor : Color.secondary.opacity(0.45))
            }
            .buttonStyle(.borderless)
            .disabled(!enabled || displayedValue <= 0.001)
            .accessibilityLabel("降低\(accessibilityLabel)")

            Slider(
                value: Binding(
                    get: { displayedValue },
                    set: { newValue in
                        let clamped = min(1, max(0, newValue))
                        localValue = clamped
                        onChange(Float(clamped))
                        // 点击滑槽 / VoiceOver 步进可能不触发完整的 onEditingChanged(true -> false)，防抖兜底提交终值。
                        if !isEditing {
                            debounceTask?.cancel()
                            debounceTask = Task {
                                try? await Task.sleep(nanoseconds: 150_000_000)
                                guard !Task.isCancelled else { return }
                                onCommit(Float(clamped), true)
                            }
                        }
                    }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    isEditing = editing
                    debounceTask?.cancel()
                    debounceTask = nil
                    if !editing {
                        onCommit(Float(localValue), false)
                    }
                }
            )
            .disabled(!enabled)
            .accessibilityLabel(accessibilityLabel)

            Button {
                adjust(by: step)
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.body)
                    .foregroundStyle(enabled && displayedValue < 0.999 ? Color.accentColor : Color.secondary.opacity(0.45))
            }
            .buttonStyle(.borderless)
            .disabled(!enabled || displayedValue >= 0.999)
            .accessibilityLabel("提高\(accessibilityLabel)")

            Text("\(Int(round(displayedValue * 100)))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .onAppear {
            localValue = Double(min(1, max(0, value)))
        }
        .onChange(of: value) { _, newValue in
            if !isEditing {
                localValue = Double(min(1, max(0, newValue)))
            }
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
        }
    }

    private func adjust(by delta: Float) {
        debounceTask?.cancel()
        debounceTask = nil
        let next = min(1, max(0, round((Float(displayedValue) + delta) * 20) / 20))
        localValue = Double(next)
        onCommit(next, false)
    }
}

@MainActor
struct LanListenTogetherPanel: View {
    var useSheetMaterial: Bool = false
    var cloudInRoom: Bool = false

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject private var manager = LanListenTogetherManager.shared

    @State private var manualAddress = ""
    @State private var isManualExpanded = false
    @State private var isPermissionsExpanded = false
    @State private var isAdvancedExpanded = false
    @State private var showLeaveConfirm = false
    @State private var statusMessage: String?

    private let nudgeSteps: [Int] = [-500, -100, -50, -10, 10, 50, 100, 500]

    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }

    private var panelSpacing: CGFloat { isCompactHeight ? 8 : 14 }
    private var cardSpacing: CGFloat { isCompactHeight ? 8 : 12 }
    private var cardPadding: CGFloat { isCompactHeight ? 12 : 16 }

    private var members: [LanMember] { manager.room?.members ?? [] }
    private var isBusy: Bool {
        manager.phase == .connecting || manager.phase == .syncing || manager.phase == .reconnecting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: panelSpacing) {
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

    private func errorCard(_ error: String) -> some View {
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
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
    }

    @ViewBuilder
    private var statusBanners: some View {
        if isBusy {
            ListenTogetherCard(
                useSheetMaterial: useSheetMaterial,
                contentSpacing: cardSpacing,
                contentPadding: cardPadding
            ) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(manager.phase == .reconnecting ? "连接中断，正在重连局域网房间…" : "正在连接局域网房间…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }

        if !manager.active, let error = manager.errorMessage {
            errorCard(error)
        } else if manager.errorMessage == nil, let status = statusMessage {
            ListenTogetherCard(
                useSheetMaterial: useSheetMaterial,
                contentSpacing: cardSpacing,
                contentPadding: cardPadding
            ) {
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

        if cloudInRoom && !manager.active {
            ListenTogetherCard(
                useSheetMaterial: useSheetMaterial,
                contentSpacing: cardSpacing,
                contentPadding: cardPadding
            ) {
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
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
            Label("局域网一起听", systemImage: "wifi")
                .font(.headline)
            Text("同一 Wi-Fi 或个人热点下直连同步播放，无需云端服务器；支持毫秒级进度微调与 App 内独立音量增益。创建房间将使用当前播放队列与歌曲。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        // 2. 设备名输入 + 创建局域网房间
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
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
            .buttonStyle(ListenTogetherPrimaryButtonStyle())
            .disabled(actionBlocked)
        }

        // 3. 附近房间列表
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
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
        LanCollapsibleCard(
            title: "手动输入地址加入",
            systemImage: "network",
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding,
            isExpanded: $isManualExpanded
        ) {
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
                .buttonStyle(ListenTogetherPrimaryButtonStyle())
                .disabled(trimmed.isEmpty || actionBlocked)
            }
            .padding(.top, 4)
        }
    }

    // MARK: - In Room

    @ViewBuilder
    private var inRoomContent: some View {
        // 1. 房间与播放主卡
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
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

            Label(trackTitle ?? "暂无正在播放的歌曲", systemImage: "music.note")
                .font(.subheadline)
                .foregroundStyle(trackTitle == nil ? Color.secondary : Color.primary)
                .lineLimit(1)

            HStack(spacing: 12) {
                Button {
                    manager.togglePlayPause()
                } label: {
                    Label(
                        manager.playing ? "暂停" : "播放",
                        systemImage: manager.playing ? "pause.fill" : "play.fill"
                    )
                    .contentTransition(.identity)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(ListenTogetherPrimaryButtonStyle())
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
            .transaction { $0.animation = nil }

            if !manager.hosting && manager.synced && !manager.canPlayPause {
                Text("房主未开启成员播放控制")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if playbackStageStatusText != nil || hasTransferProgress {
                playbackStageAndTransferSection
            }
        }

        if let error = manager.errorMessage {
            errorCard(error)
        }

        // 后台中断提示（置于播放控制主卡下方、成员设备列表上方）
        if let warning = manager.backgroundWarning {
            ListenTogetherCard(
                useSheetMaterial: useSheetMaterial,
                contentSpacing: cardSpacing,
                contentPadding: cardPadding
            ) {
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

        // 2. 成员设备列表（每成员 App 内音量滑杆）
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Label("成员设备 · \(members.count)", systemImage: "person.2")
                    .font(.headline)
                Text("滑杆调节各设备 App 内音量增益（0–100%，受 iOS 系统音量上限限制）；无权限的成员不可调")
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

        // 3. 房间音量滑杆（App 内增益 + 本机系统音量状态）
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
            HStack {
                Label("房间音量", systemImage: "speaker.wave.2")
                    .font(.headline)
                Spacer()
                Text("本机系统音量 \(Int(round(Double(manager.systemVolume) * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(manager.isSystemVolumeLow ? Color.orange : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(EchoSurfaceTokens.level2, in: Capsule())
            }

            LanVolumeSliderRow(
                value: manager.effectiveRoomVolume(),
                enabled: manager.canSetVolume,
                accessibilityLabel: "房间音量增益",
                onChange: { manager.adjustVolume($0, commit: false) },
                onCommit: { manager.adjustVolume($0, commit: true, debounced: $1) }
            )

            if manager.isSystemVolumeLow {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "speaker.slash.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("当前 iOS 系统音量较低（\(Int(round(Double(manager.systemVolume) * 100)))%），App 内增益无法突破系统音量上限，请按侧边音量键调高。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Text(manager.canSetVolume
                 ? "App 内音量增益（0–100%，受 iOS 系统音量上限限制）；拖动可统一调节全房设备，不影响硬件系统音量。"
                 : "房主未开启成员房间音量权限，仅可调节上方自己设备的 App 内增益（受 iOS 系统音量上限限制）。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        // 4. 权限折叠卡（仅房主，真实三权限）
        if manager.hosting {
            LanCollapsibleCard(
                title: "房间权限",
                systemImage: "lock.shield",
                useSheetMaterial: useSheetMaterial,
                contentSpacing: cardSpacing,
                contentPadding: cardPadding,
                isExpanded: $isPermissionsExpanded
            ) {
                VStack(spacing: 10) {
                    Toggle(isOn: permissionBinding(\.playPause)) {
                        Text("允许成员播放 / 暂停")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 3)
                    .padding(.trailing, 4)

                    Divider()

                    Toggle(isOn: permissionBinding(\.seek)) {
                        Text("允许成员切歌 / 跳转 / 编辑队列")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 3)
                    .padding(.trailing, 4)

                    Divider()

                    Toggle(isOn: permissionBinding(\.volume)) {
                        Text("允许成员调节房间音量")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 3)
                    .padding(.trailing, 4)

                    Text("成员离开房间时全房会自动暂停。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 4)
                .disabled(!manager.synced)
            }
        }

        // 5. 高级折叠卡（nudge / RTT / 房间地址 / 传输量）
        LanCollapsibleCard(
            title: "高级同步与诊断",
            systemImage: "wrench.and.screwdriver",
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding,
            isExpanded: $isAdvancedExpanded
        ) {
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
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                    spacing: 8
                ) {
                    ForEach(nudgeSteps, id: \.self) { step in
                        let atBoundary = (step < 0 && manager.nudgeMs <= -LanSessionPolicy.maxNudgeMs)
                            || (step > 0 && manager.nudgeMs >= LanSessionPolicy.maxNudgeMs)
                        Button {
                            manager.nudge(step)
                        } label: {
                            Text(step > 0 ? "+\(step)ms" : "\(step)ms")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .disabled(atBoundary)
                    }
                }

                if manager.nudgeMs != 0 {
                    Button("重置偏移为 0 ms") {
                        manager.resetNudge()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }

                Text("可调范围 ±5000 ms。正数提前、负数推迟本机播放；正向微调越大，起播等待时间越长，播放中调整可能触发全房重新准备。")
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
            .padding(.top, 4)
        }

        // 6. 退出 / 解散按钮（重连中也可退出取消重连）
        ListenTogetherCard(
            useSheetMaterial: useSheetMaterial,
            contentSpacing: cardSpacing,
            contentPadding: cardPadding
        ) {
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
    private var playbackStageAndTransferSection: some View {
        let stageStatusText = playbackStageStatusText
        if isCompactHeight, let stageStatusText, hasTransferProgress {
            HStack(alignment: .center, spacing: 12) {
                stageStatusRow(stageStatusText, singleLine: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                transferProgressView(progress: transferProgress, compactInline: true)
            }
            .transaction { $0.animation = nil }
        } else {
            VStack(alignment: .leading, spacing: isCompactHeight ? 8 : 12) {
                if let stageStatusText {
                    stageStatusRow(stageStatusText, singleLine: false)
                }

                if hasTransferProgress {
                    transferProgressView(progress: transferProgress, compactInline: false)
                }
            }
            .transaction { $0.animation = nil }
        }
    }

    private func stageStatusRow(_ text: String, singleLine: Bool) -> some View {
        let maxLines: Int? = singleLine ? 1 : nil
        return HStack(spacing: singleLine ? 6 : 8) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(maxLines)
        }
    }

    private func transferProgressView(progress: Double?, compactInline: Bool) -> some View {
        let headerSpacing: CGFloat? = compactInline ? 6 : nil
        let spacerMinLength: CGFloat? = compactInline ? 4 : nil
        let maxLines: Int? = compactInline ? 1 : nil
        let maxWidth: CGFloat? = compactInline ? 240 : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: headerSpacing) {
                Text("音频传输")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(maxLines)
                Spacer(minLength: spacerMinLength)
                Text(transferText(progress: progress))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(maxLines)
                    .layoutPriority(compactInline ? 1 : 0)
            }
            if let progress {
                ProgressView(value: progress)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }

    @ViewBuilder
    private func memberRow(_ member: LanMember) -> some View {
        let isSelf = member.clientId == manager.selfID
        let displayName = member.username.isEmpty ? "未命名设备" : member.username
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(displayName)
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

            LanVolumeSliderRow(
                value: manager.effectiveVolume(for: member),
                enabled: manager.canSetVolume(for: member),
                accessibilityLabel: "\(displayName) 音量增益",
                onChange: { manager.adjustVolume($0, member: member.clientId, commit: false) },
                onCommit: { manager.adjustVolume($0, member: member.clientId, commit: true, debounced: $1) }
            )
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

    private var playbackStageStatusText: String? {
        if manager.preparing {
            return "全房准备同步播放中…"
        }
        if manager.awaitingScheduledStart {
            return "全员输出就绪，同步倒计时起播中…"
        }
        return nil
    }

    private var hasTransferProgress: Bool {
        manager.totalBytes > 0 || manager.receivedBytes > 0
    }

    private var transferProgress: Double? {
        manager.totalBytes > 0
            ? min(1, Double(manager.receivedBytes) / Double(manager.totalBytes))
            : nil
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
