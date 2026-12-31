import SwiftUI

@MainActor
struct NlaSettingsSection: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject var nla: NlaController

    var body: some View {
        Section {
            Toggle("逐字歌词本地对齐（实验性）", isOn: Binding(
                get: { nla.enabled }, set: { nla.setEnabled($0, player: player) }
            ))
            if nla.enabled {
                Toggle("自动校准歌词偏移（实验性）", isOn: Binding(
                    get: { nla.autoOffsetEnabled }, set: { nla.setAutoOffsetEnabled($0, player: player) }
                ))
                NavigationLink {
                    NlaModelManagement(nla: nla)
                } label: {
                    LabeledContent("模型与缓存", value: sizeText(nla.usage.total))
                }
            }
        } footer: {
            Text(footerText)
        }
        .onAppear { if nla.enabled { nla.refreshUsage() } }
    }

    private var footerText: String {
        if !nla.enabled {
            return "默认关闭 · 基于 NeriPlayer 的 nla-t-v1 模型（CC BY-NC-SA 4.0）"
        }
        if nla.autoOffsetEnabled {
            return "自动校准仅对本地、已下载或已有完整缓存的歌曲在已安装模型时运行，绝不自动下载音频或模型，只调整单曲歌词延迟；逐字对齐仍需手动触发。"
        }
        return "已开启手动入口。仅在手动操作时下载模型或对齐歌曲。若开启自动校准，仅使用本地、已下载或完整缓存音频，绝不自动下载音频或模型，只调整单曲歌词延迟；逐字仍需手动。"
    }
}

private func sizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

@MainActor
private struct NlaModelManagement: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject var nla: NlaController
    @AppStorage("echo.nla.downloadBase") private var base = NlaArtifact.primary
    @State private var confirmingClear = false

    var body: some View {
        List {
            Section("模型与缓存") {
                LabeledContent("模型占用（已安装 \(nla.usage.installed) / 2）", value: sizeText(nla.usage.models))
                LabeledContent("按歌缓存占用", value: sizeText(nla.usage.cache))
                LabeledContent("总计占用", value: sizeText(nla.usage.total))
                Button("清理占用", role: .destructive) { confirmingClear = true }
                    .disabled(nla.busy || nla.usage.total == 0)
                    .confirmationDialog("清理模型、发音表和所有歌曲的对齐缓存？", isPresented: $confirmingClear,
                                        titleVisibility: .visible) {
                        Button("清理占用", role: .destructive) { nla.remove(player, all: true) }
                    }
            }

            Section {
                TextField("模型下载地址（默认 Gitee）", text: $base, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote)
                HStack {
                    Button("Gitee 源") { base = NlaArtifact.primary }.disabled(base == NlaArtifact.primary)
                    Spacer()
                    Button("三丰云备用源") { base = NlaArtifact.mirror }.disabled(base == NlaArtifact.mirror)
                }
                .buttonStyle(.borderless)
                Button("下载并校验") {
                    base = NlaArtifact.migratedBase(base)
                    nla.download(base: base)
                }
            } header: {
                Text("模型下载地址（默认 Gitee）")
            } footer: {
                Text("只需下载模型与发音表（约 6.7 MB）。逐个校验大小与 SHA-256，失败可重试。三丰云备用源使用未加密的 HTTP。")
            }
            .disabled(nla.busy || !nla.enabled)

            Section("逐字歌词本地对齐") {
                NlaSongActions(nla: nla, quick: false)
            }

            Section("来源与许可") {
                Text("NeriPlayer 逐字对齐模型 nla-t-v1，按原样下载。训练来源包括 GTSinger、M4Singer、FMA 与 ZIPA。")
                Link("CC BY-NC-SA 4.0（署名、非商业性使用、相同方式共享）",
                     destination: URL(string: "https://creativecommons.org/licenses/by-nc-sa/4.0/")!)
                Text("iOS 版通过 SwiftPM 链接 ExecuTorch 1.5.1 和 XNNPACK（BSD-3-Clause）。")
                Text("发音表来自 pypinyin、pinyin-data（MIT）、CMUdict（BSD 类）和 UniDic（BSD-3-Clause）。")
                NavigationLink("查看上游署名与许可声明") {
                    ScrollView {
                        Text(notice).font(.footnote).textSelection(.enabled).padding()
                    }
                    .navigationTitle("署名与许可")
                }
            }
            .font(.footnote)
        }
        .navigationTitle("逐字歌词对齐模型管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let migrated = NlaArtifact.migratedBase(base)
            if migrated != base { base = migrated }
            nla.refreshUsage()
        }
    }

    private var notice: String {
        guard let url = Bundle.main.url(forResource: "nla-NOTICE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "无法读取上游许可声明" }
        return text
    }
}

@MainActor
struct NlaSongActions: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject var nla: NlaController
    let quick: Bool
    var compact = false

    private var loading: Bool { player.lyricSourceStatus.loadState == .loading }

    private var explanation: String {
        if !nla.enabled { return "未开启。开启后可对当前歌曲生成逐字时间（需先在设置中下载模型）。" }
        if nla.source?.hadOriginalWordTiming == true && !loading {
            return nla.applied ? "正在显示本地对齐结果，撤销后将恢复原始逐字歌词。" :
                "当前歌词已有逐字时间，若与音频不同步可重新对齐，随时可撤销恢复原逐字。"
        }
        if nla.applied { return "当前歌曲已生成逐字对齐并在显示中。" }
        if loading { return "正在获取歌词…" }
        if nla.source == nil { return nla.unavailable }
        return "用本地模型生成逐字时间。无完整缓存时会临时拉取音频，对齐后自动删除，不进下载列表。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if quick {
                        Text("逐字歌词本地对齐").font(.caption.weight(.medium))
                            .layoutPriority(1)
                    }
                    Text(explanation).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            } else {
                if quick { Text("逐字歌词本地对齐").font(.subheadline.weight(.medium)) }
                Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !nla.status.isEmpty {
                HStack {
                    if nla.busy { ProgressView().controlSize(.small) }
                    Text(nla.status).font(compact ? .caption2 : .caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            EchoGlassContainer(spacing: 8) {
                HStack {
                    if nla.busy {
                        if nla.canCancel { Button("取消", role: .cancel) { nla.cancel() } }
                    } else if !nla.enabled {
                        Button("开启逐字对齐") { nla.setEnabled(true, player: player) }
                    } else if !loading, nla.source != nil {
                        Button(nla.applied ? "重新对齐" : (nla.source?.hadOriginalWordTiming == true ? "重新对齐当前歌曲" : "对齐当前歌曲")) {
                            nla.align(player)
                        }
                        if nla.applied {
                            Button("撤销对齐", role: .destructive) { nla.remove(player, all: false) }
                        }
                    }
                }
                .buttonStyle(EchoGlassActionButtonStyle(prominent: !nla.busy))
            }
            .controlSize(.small)
        }
        .onAppear { nla.refreshSidecar(player) }
    }
}

/// 顶层自动校准撤销条宿主：独立订阅 NlaController，避免主界面随 NLA 状态重绘。
@MainActor
struct NlaAutoOffsetUndoOverlay: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject var nla: NlaController

    var body: some View {
        Group {
            if let notice = nla.undoNotice {
                NlaAutoOffsetUndoBar(
                    notice: notice,
                    onUndo: { nla.undoAutoOffset(player) },
                    onDismiss: { nla.dismissUndoNotice() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: nla.undoNotice)
    }
}

@MainActor
struct NlaAutoOffsetUndoBar: View {
    let notice: NlaAutoOffsetUndoNotice
    let onUndo: () -> Void
    let onDismiss: () -> Void

    private var offsetText: String {
        String(format: "%+.1fs", notice.offsetSeconds)
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("已自动校准歌词偏移 \(offsetText)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(notice.songTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("撤销", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .echoGlassCapsule(fallback: .regular)
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }
}
