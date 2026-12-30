import SwiftUI

/// DLNA 投屏 sheet. No-arg init: uses the EnvironmentObject player and the
/// shared DlnaCastManager (state survives sheet dismissal while casting).
/// Present from FullPlayerView: `.sheet(isPresented: $showDlnaCastSheet) { DlnaCastView() }`
@MainActor
struct DlnaCastView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var manager = DlnaCastManager.shared

    @State private var showManualAdd = false
    @FocusState private var manualInputFocused: Bool
    @State private var manualInput = ""
    @State private var editingDevice: DlnaSavedDevice?
    @State private var manualError: String?
    @State private var isAddingManual = false
    @State private var manualTask: Task<Void, Never>?
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var volumeValue: Double = 50
    @State private var isAdjustingVolume = false
    @State private var showDiagnostics = false
    @State private var removeDeviceConfirmation = DestructiveConfirmationState<DlnaSavedDevice>()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let device = manager.activeDevice {
                        castingSection(device)
                    }
                    deviceSection
                    if let error = manager.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(PlayerSheetCard().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                    }
                    if !manager.scanDiagnostics.isEmpty || !manager.manualDiagnostics.isEmpty {
                        diagnosticsSection
                    }
                    Text("投屏走局域网直连原样转发（绕过系统代理），不转码，音质和本机播放一致。手机需要和电视/音箱连同一个 Wi-Fi；投屏期间 Echo 会在后台保持转发，请不要划掉 App。首次搜索若弹出「本地网络」权限提示，请在授权后点击左上角重新搜索；若仍未发现，可尝试手动输入设备 IP。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .navigationTitle("DLNA 投屏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        manager.scan()
                    } label: {
                        if manager.isScanning {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("重新搜索设备")
                }
            }
            .onAppear {
                manager.attach(player: player)
                if !manager.isScanning {
                    manager.scan()
                }
                if let volume = manager.volume { volumeValue = Double(volume) }
            }
            .onDisappear { manualTask?.cancel() }
            .onChange(of: manager.discoveryLimited, initial: true) { _, limited in
                if limited { showManualAdd = true }
            }
            .onChange(of: manager.volume) { _, newValue in
                if let newValue, !isAdjustingVolume { volumeValue = Double(newValue) }
            }
            .echoDestructiveConfirmation($removeDeviceConfirmation) { saved in
                DestructiveConfirmationSpec(
                    title: "移除已保存设备「\(saved.name)」？",
                    message: "将从已保存的手动 DLNA 设备列表中删除该设备，下次连接需重新输入地址。",
                    confirmTitle: "移除设备"
                )
            } onConfirm: { saved in
                if editingDevice == saved { editAddress(nil) }
                manager.removeManualDevice(saved)
            }
        }
        .playerSheet(expand: manualInputFocused)
    }

    // MARK: Casting controls

    @ViewBuilder
    private func castingSection(_ device: DlnaDevice) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "tv.fill")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline)
                    Text(manager.currentTitle.map { "正在投屏：\($0)" } ?? "正在投屏")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { isSeeking ? seekValue : manager.position },
                        set: { seekValue = $0 }
                    ),
                    in: 0...max(manager.duration, 1)
                ) { editing in
                    if editing {
                        isSeeking = true
                        seekValue = manager.position
                    } else {
                        // Keep showing the target until the renderer
                        // confirms; manager.position only moves on SOAP
                        // success, so a failure snaps the slider back.
                        Task {
                            await manager.seek(to: seekValue)
                            isSeeking = false
                        }
                    }
                }
                HStack {
                    Text(Self.timeLabel(isSeeking ? seekValue : manager.position))
                    Spacer()
                    Text(Self.timeLabel(manager.duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 28) {
                Button {
                    Task { await manager.togglePlayPause() }
                } label: {
                    Image(systemName: manager.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 52, height: 52)
                        .background(EchoSurfaceTokens.level2, in: Circle())
                }
                .accessibilityLabel(manager.isPlaying ? "暂停投屏" : "继续投屏")

                Button(role: .destructive) {
                    Task { await manager.stopCast(resumeLocal: true) }
                } label: {
                    Label("停止投屏，回到本机", systemImage: "iphone")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(EchoSurfaceTokens.level2, in: Capsule())
                }
                Spacer()
            }

            if manager.volume != nil {
                HStack(spacing: 10) {
                    Button {
                        Task { await manager.setMuted(!manager.isMuted) }
                    } label: {
                        Image(systemName: manager.isMuted || volumeValue == 0
                              ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .accessibilityLabel(manager.isMuted ? "取消静音" : "静音")
                    Slider(value: $volumeValue, in: 0...100, step: 1) { editing in
                        isAdjustingVolume = editing
                        if !editing {
                            Task {
                                await manager.setVolume(Int(volumeValue.rounded()))
                                // Snap back if the renderer rejected it.
                                if let volume = manager.volume {
                                    volumeValue = Double(volume)
                                }
                            }
                        }
                    }
                    Text("\(Int(volumeValue.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
        }
        .padding(16)
        .background(PlayerSheetCard().clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    // MARK: Device list

    @ViewBuilder
    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("投屏设备").font(.headline)
                Spacer()
                Button {
                    editAddress(nil)
                } label: {
                    Label("手动添加", systemImage: "plus")
                        .font(.subheadline)
                }
            }

            if showManualAdd {
                manualAddSection
            }

            if manager.isScanning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在搜索局域网设备…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }

            if let message = manager.discoveryMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }

            ForEach(manager.devices) { device in
                HStack {
                    deviceRow(device)
                    if let saved = manager.savedDevices.first(where: { $0.id == device.id }) {
                        savedMenu(saved)
                    }
                }
            }
            ForEach(manager.savedDevices) { saved in
                if !manager.devices.contains(where: { $0.id == saved.id }) {
                    HStack {
                        Text(saved.name).lineLimit(1)
                        Spacer()
                        Text(manager.isScanning ? "正在验证" : "未验证").foregroundStyle(.secondary)
                        savedMenu(saved)
                    }
                    .font(.footnote)
                }
            }
        }
    }

    private func savedMenu(_ saved: DlnaSavedDevice) -> some View {
        Menu {
            Button("重新连接") { Task { await manager.reconnect(saved) } }
            Button("修改地址") { editAddress(saved) }
            Button("移除", role: .destructive) {
                removeDeviceConfirmation.request(saved)
            }
        } label: {
            Label("已保存设备", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                .frame(width: 40, height: 44)
        }
        .disabled(isAddingManual)
    }

    @ViewBuilder
    private func deviceRow(_ device: DlnaDevice) -> some View {
        let isActive = manager.activeDevice?.id == device.id
        Button {
            if isActive {
                Task { await manager.stopCast(resumeLocal: true) }
            } else {
                Task { await manager.castCurrent(to: device) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isActive ? "tv.fill" : "tv")
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.body.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !device.subtitle.isEmpty {
                        Text(device.subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if isActive {
                    Text("投屏中")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(EchoSurfaceTokens.level2, in: Capsule())
                } else {
                    Image(systemName: "play.circle")
                        .foregroundStyle(Color.primary.opacity(0.82))
                }
            }
            .padding(14)
            .background(PlayerSheetCard().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func editAddress(_ saved: DlnaSavedDevice?) {
        guard !isAddingManual else { return }
        editingDevice = saved
        manualInput = saved?.location.absoluteString ?? ""
        manualError = nil
        showManualAdd = true
    }

    /// Inline manual-add form: failures show here instead of re-presenting
    /// an alert (which also dropped the typed IP's context).
    @ViewBuilder
    private var manualAddSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingDevice == nil ? "手动添加设备" : "修改设备地址").font(.subheadline.weight(.medium))
            Text("输入 IP、IP:端口或完整 HTTP(S) 描述地址。设备需可达并支持 DLNA 单播或描述文件访问。验证成功后保存在本机。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                TextField("设备 IP，如 192.168.1.20", text: $manualInput)
                    .disabled(isAddingManual)
                    .focused($manualInputFocused)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(EchoSurfaceTokens.level2, in: Capsule())
                Button(editingDevice == nil ? "添加" : "保存") { addManual() }
                    .font(.subheadline.weight(.medium))
                    .disabled(manualInput.trimmingCharacters(in: .whitespaces).isEmpty || isAddingManual)
                Button("取消") {
                    editingDevice = nil
                    showManualAdd = false
                    manualError = nil
                }
                .disabled(isAddingManual)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            if isAddingManual {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在连接设备…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let manualError {
                Text(manualError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PlayerSheetCard().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
    }

    private func addManual() {
        let input = manualInput
        isAddingManual = true
        manualError = nil
        let editing = editingDevice
        manualTask = Task {
            defer {
                isAddingManual = false
                manualTask = nil
            }
            do {
                try await manager.addManualDevice(input: input, replacing: editing)
                editingDevice = nil
                manualInput = ""
                showManualAdd = false
            } catch is CancellationError {
                return
            } catch {
                // Stay inline with the error; the typed IP is kept for fixing.
                manualError = (error as? LocalizedError)?.errorDescription ?? "添加失败，请检查 IP 后重试。"
            }
        }
    }

    private var diagnosticsSection: some View {
        DisclosureGroup("搜索诊断", isExpanded: $showDiagnostics) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(manager.scanDiagnostics.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !manager.manualDiagnostics.isEmpty {
                    if !manager.scanDiagnostics.isEmpty {
                        Divider().padding(.vertical, 2)
                    }
                    ForEach(Array(manager.manualDiagnostics.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
        .font(.footnote.weight(.medium))
        .padding(12)
        .background(PlayerSheetCard().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
    }

    private static func timeLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.towardZero)) ?? 0)
        if total >= 3600 {
            return String(format: "%ld:%02ld:%02ld", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%ld:%02ld", total / 60, total % 60)
    }
}
