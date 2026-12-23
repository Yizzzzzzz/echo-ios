import SwiftUI

/// 083 歌词编辑、本地持久化覆盖、恢复原版、偏移微调与候选匹配
@MainActor
struct LyricsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var lrcText = ""
    @State private var searchKeyword = ""
    @State private var candidates: [LyricCandidate] = []
    @State private var isSearching = false
    @State private var statusMessage: String?

    private let client = LyricsClient()

    private var song: Song? { player.currentSong }

    var body: some View {
        NavigationStack {
            List {
                if let song {
                    Section("偏移微调") {
                        Stepper(
                            value: Binding(
                                get: { player.lyricOffsetSteps },
                                set: { player.setLyricOffset($0) }
                            ),
                            in: -600...600
                        ) {
                            Text(String(format: "歌词延迟 %+.1f 秒", player.lyricOffset))
                                .monospacedDigit()
                        }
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
                            Button("搜索") {
                                Task { await searchCandidates() }
                            }
                            .buttonStyle(.borderedProminent)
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
                                LyricsOverrideStore.removeOverride(for: song.id)
                                player.reloadLyrics()
                                dismiss()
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
                    .disabled(song == nil)
                }
            }
            .onAppear {
                if let song {
                    let display = library.displaySong(song)
                    searchKeyword = "\(display.title) \(display.artist)"
                    if let saved = LyricsOverrideStore.overrideText(for: song.id) {
                        lrcText = saved
                    } else {
                        lrcText = LyricsClient.formatLRC(player.lyrics)
                    }
                }
            }
        }
    }

    private func saveOverride() {
        guard let song else { return }
        let trimmed = lrcText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            LyricsOverrideStore.removeOverride(for: song.id)
        } else {
            LyricsOverrideStore.saveOverride(lrcText, for: song.id)
        }
        player.reloadLyrics()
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
                duration: player.duration > 0 ? player.duration : song.duration,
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
            let downloaded = try await client.downloadCandidate(candidate)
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
