import SwiftUI

/// 083 歌词编辑、本地持久化覆盖、恢复原版、偏移微调与候选匹配
@MainActor
struct LyricsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @State private var lrcText = ""
    @State private var originalText = ""
    @State private var song: Song?
    @State private var searchKeyword = ""
    @State private var candidates: [LyricCandidate] = []
    @State private var isSearching = false
    @State private var statusMessage: String?
    @State private var restoreConfirmation = DestructiveConfirmationState<String>()

    private let client = LyricsClient()

    var body: some View {
        NavigationStack {
            List {
                if let song, song.platform == .ximalaya {
                    ContentUnavailableView(
                        "不支持歌词编辑",
                        systemImage: "doc.text",
                        description: Text("喜马拉雅有声内容仅展示声音文稿，不支持手动歌词编辑或跨平台歌词匹配。")
                    )
                } else if let song {
                    if song.id == player.currentSong?.id {
                        Section {
                            LyricOffsetControlView()
                        } header: {
                            Text("偏移微调")
                        } footer: {
                            Text("正值延后歌词显示，负值提前歌词显示（每次 ±0.5 秒），与当前来源默认偏移叠加生效。")
                        }
                    } else {
                        Text("正在编辑《\(library.displaySong(song).title)》，保存只会修改这首歌。")
                    }

                    Section {
                        TextEditor(text: $lrcText)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 220)
                    } header: {
                        Text("LRC 歌词内容")
                    } footer: {
                        Text("支持双行同时间戳（第一行原文、第二行翻译、第三行音译）。保存后仅覆盖当前歌曲。")
                    }

                    Section {
                        HStack {
                            TextField("搜索候选歌词关键词", text: $searchKeyword)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                Task { await searchCandidates() }
                            } label: {
                                Text("搜索")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .foregroundStyle(theme.onAccentColor)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(theme.accentColor, in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .opacity((isSearching || searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? 0.45 : 1)
                            .disabled(isSearching || searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if isSearching {
                            HStack {
                                ProgressView()
                                Text("正在搜索候选歌词…").font(.caption).foregroundStyle(.secondary)
                            }
                        } else if !candidates.isEmpty {
                            ForEach(candidates) { item in
                                Button {
                                    Task { await applyCandidate(item) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("\(item.artist.isEmpty ? "未知歌手" : item.artist) · \(item.source)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("重新匹配歌词")
                    } footer: {
                        Text("候选列表通过酷狗歌词接口检索；网易云/QQ 接口不提供多候选检索，可直接编辑或导入 LRC 文本。")
                    }

                    if LyricsOverrideStore.hasOverride(for: song.id) {
                        Section {
                            Button("恢复原版歌词", role: .destructive) {
                                restoreConfirmation.request(song.id)
                            }
                        }
                    }

                    if let statusMessage {
                        Section {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ContentUnavailableView("当前无播放歌曲", systemImage: "music.note")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("编辑与匹配歌词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveOverride()
                    }
                    .fontWeight(.semibold)
                    .disabled(song == nil || song?.platform == .ximalaya)
                }
            }
            .onChange(of: player.currentSong?.id, initial: true) { _, _ in
                // 切歌时保留草稿和原编辑目标，避免误写下一首。
                if self.song == nil, let song = player.currentSong {
                    self.song = song
                    let display = library.displaySong(song)
                    searchKeyword = "\(display.title) \(display.artist)"
                    if let saved = LyricsOverrideStore.overrideText(for: song.id) {
                        lrcText = saved
                    } else {
                        lrcText = LyricsClient.formatLRC(player.originalLyrics, preserveWords: true)
                    }
                    originalText = lrcText
                }
            }
            .echoDestructiveConfirmation($restoreConfirmation) { _ in
                DestructiveConfirmationSpec(
                    title: "恢复原版歌词？",
                    message: "将删除这首歌曲的自定义歌词覆盖并恢复为在线/原版歌词，已编辑的内容无法恢复。",
                    confirmTitle: "恢复原版歌词"
                )
            } onConfirm: { songId in
                LyricsOverrideStore.removeOverride(for: songId)
                if player.currentSong?.id == songId { player.reloadLyrics() }
                dismiss()
            }
        }
        .echoPresentedSemanticReset()
    }

    private func saveOverride() {
        // 微调已即时保存。未编辑的 LRC 再写成自定义歌词会丢掉逐字时间和来源偏移。
        guard let song, lrcText != originalText else {
            dismiss()
            return
        }
        let trimmed = lrcText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !song.isBiliSubtitleEligible {
            // 清空保存等同恢复原版：已有自定义歌词时走二次确认，不可绕过。
            if LyricsOverrideStore.hasOverride(for: song.id) {
                restoreConfirmation.request(song.id)
                return
            }
            LyricsOverrideStore.removeOverride(for: song.id)
        } else {
            LyricsOverrideStore.saveOverride(trimmed.isEmpty ? "" : lrcText, for: song.id)
        }
        if player.currentSong?.id == song.id { player.reloadLyrics() }
        dismiss()
    }

    private func searchCandidates() async {
        guard let song else { return }
        isSearching = true
        statusMessage = nil
        defer { isSearching = false }
        do {
            candidates = try await client.searchCandidates(
                keyword: searchKeyword,
                duration: player.currentSong?.id == song.id && player.duration > 0 ? player.duration : song.duration,
                hash: song.raw["hash"] ?? ""
            )
            if candidates.isEmpty {
                statusMessage = "未找到匹配候选歌词，请调整关键词或手动编辑。"
            }
        } catch {
            statusMessage = "搜索失败：\(error.localizedDescription)"
        }
    }

    private func applyCandidate(_ candidate: LyricCandidate) async {
        isSearching = true
        statusMessage = nil
        defer { isSearching = false }
        do {
            let downloaded = try await client.downloadCandidate(candidate, preferWords: player.preferWordLyrics)
            if downloaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusMessage = "该候选歌词为空，请尝试其他条目。"
            } else {
                lrcText = downloaded
                statusMessage = "已填入候选歌词，点击右上角「保存」生效。"
            }
        } catch {
            statusMessage = "下载候选歌词失败：\(error.localizedDescription)"
        }
    }
}
