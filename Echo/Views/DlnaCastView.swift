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
    @State private var manualInput = ""
    @State private var manualError: String?
    @State private var isAddingManual = false
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var volumeValue: Double = 50
    @State private var isAdjustingVolume = false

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
                            .background(EchoSurfaceTokens.level1,
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    Text("投屏走局域网原样转发，不转码，音质和本机播放一致。手机需要和电视/音箱连同一个 Wi-Fi；投屏期间 Echo 会在后台保持转发，请不要划掉 App。自动搜索受系统组播权限限制（侧载安装拿不到这个权限），搜不到不代表设备不支持——手动添加 IP 更可靠。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(EchoSurfaceTokens.level0.ignoresSafeArea())
            .navigationTitle("DLNA 投屏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        manager.scan()
                    } label: {
                        if manager.isScanning {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(manager.isScanning)
                    .accessibilityLabel("重新搜索设备")
                }
            }
            .onAppear {
                manager.attach(player: player)
                if manager.devices.isEmpty && !manager.isScanning {
                    manager.scan()
                }
                if let volume = manager.volume { volumeValue = Double(volume) }
            }
            .onChange(of: manager.volume) { _, newValue in
                if let newValue, !isAdjustingVolume { volumeValue = Double(newValue) }
            }
        }
        .echoPresentedSemanticReset()
        .presentationDetents([.medium, .large])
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
        .background(EchoSurfaceTokens.level1,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: Device list

    @ViewBuilder
    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("投屏设备").font(.headline)
                Spacer()
                Button {
                    manualError = nil
                    showManualAdd = true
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

            if manager.devices.isEmpty && !manager.isScanning {
                VStack(alignment: .leading, spacing: 6) {
                    Text("没有发现设备").font(.subheadline.weight(.medium))
                    Text("确认电视/音箱已开机并开启 DLNA，和手机在同一个 Wi-Fi 下，然后点右上角重新搜索。自动搜索受系统组播权限限制，搜不到时请用「手动添加」输入设备 IP（更可靠），并确认「设置 > 隐私与安全性 > 本地网络」已允许 Echo。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(EchoSurfaceTokens.level1,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            ForEach(manager.devices) { device in
                deviceRow(device)
            }
        }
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
            .background(EchoSurfaceTokens.level1,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if device.isManual {
                Button(role: .destructive) {
                    manager.removeManualDevice(device)
                } label: {
                    Label("删除手动设备", systemImage: "trash")
                }
            }
        }
    }

    /// Inline manual-add form: failures show here instead of re-presenting
    /// an alert (which also dropped the typed IP's context).
    @ViewBuilder
    private var manualAddSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手动添加设备").font(.subheadline.weight(.medium))
            Text("输入电视/音箱的局域网 IP（也支持 IP:端口或完整描述地址）。手动添加走单播，不受组播权限限制。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                TextField("设备 IP，如 192.168.1.20", text: $manualInput)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(EchoSurfaceTokens.level2, in: Capsule())
                Button("添加") { addManual() }
                    .font(.subheadline.weight(.medium))
                    .disabled(manualInput.trimmingCharacters(in: .whitespaces).isEmpty || isAddingManual)
                Button("取消") {
                    showManualAdd = false
                    manualError = nil
                }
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
        .background(EchoSurfaceTokens.level1,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func addManual() {
        let input = manualInput
        isAddingManual = true
        manualError = nil
        Task {
            do {
                try await manager.addManualDevice(input: input)
                manualInput = ""
                showManualAdd = false
            } catch {
                // Stay inline with the error; the typed IP is kept for fixing.
                manualError = (error as? LocalizedError)?.errorDescription ?? "添加失败，请检查 IP 后重试。"
            }
            isAddingManual = false
        }
    }

    private static func timeLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
