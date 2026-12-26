import SwiftUI

@MainActor
struct BiliSubtitlePicker: View {
    let song: Song
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var choice: BiliSubtitleOverride
    @State private var tracks: [BiliSubtitleTrack] = []
    @State private var loading = true
    @State private var failed = false
    @State private var loggedIn = false
    @State private var request = 0
    @AppStorage(EchoPlayerStorageKeys.biliSubtitleAiOnly) private var defaultAI = true

    init(song: Song) {
        self.song = song
        _choice = State(initialValue: BiliSubtitleOverride.load(song.id))
    }

    var body: some View {
        let selection = LyricSelection(song: song, source: nil, choice: choice)
        let effective = selection.subtitles
        let usingManual = choice.defersToManualLyrics(selection.manual)
        let selected = effective.flatMap { preference in
            BiliSubtitleTrack.candidates(tracks, preference).first { $0.matches(preference) }
        }
        NavigationStack {
            List {
                Section {
                    if usingManual {
                        Text("当前使用手动歌词，选择自动或指定轨道可改用 CC 字幕。")
                            .foregroundStyle(.secondary)
                    }
                    option("关闭", selected: effective == nil && !usingManual) {
                        choice.biliSubtitleEnabled = false
                        save()
                    }
                    if loggedIn {
                        option("自动（中文优先）", selected: effective?.language == "" && effective?.trackID == nil) {
                            choice.select(nil)
                            save()
                        }
                        ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                            option(track.title, detail: track.badge, selected: selected == track) {
                                choice.select(track)
                                save()
                            }
                        }
                        if loading {
                            ProgressView("正在加载字幕轨道…")
                        } else if failed || tracks.isEmpty {
                            Text(failed ? "字幕加载失败，请检查网络或登录状态。" : "当前分 P 暂无可用字幕。")
                                .foregroundStyle(.secondary)
                            Button("重试") { request += 1 }
                        }
                    } else if !loading {
                        Text("请先在设置中登录哔哩哔哩并启用凭据。").foregroundStyle(.secondary)
                    }
                } header: {
                    Text(song.title)
                }
                if loggedIn {
                    Section {
                        Toggle("AI 字幕后备", isOn: Binding(
                            get: { choice.biliSubtitleAiOnly ?? defaultAI },
                            set: { enabled in
                                choice.biliSubtitleAiOnly = enabled
                                save(resetSource: false)
                            }
                        ))
                        .disabled(effective == nil)
                        Button("恢复全局设置") {
                            choice = BiliSubtitleOverride()
                            save()
                        }
                    } footer: {
                        Text("仅对本曲生效。关闭后备后，仍可直接选择 AI 字幕。")
                    }
                }
            }
            .navigationTitle("CC 字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .task(id: request) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: BiliSubtitleLoader.accountChanged)) { _ in
            tracks = []
            loggedIn = false
            loading = true
            request += 1
        }
        .onChange(of: player.currentSong?.id, initial: true) { _, id in
            if id != song.id { dismiss() }
        }
        .echoPresentedSemanticReset()
    }

    private func option(_ title: String, detail: String? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save(resetSource: Bool = true) {
        guard player.currentSong?.id == song.id else { dismiss(); return }
        choice.save(song.id)
        player.refreshBiliSubtitles(resetSource: resetSource)
        if loading { request += 1 }
    }

    private func load() async {
        let loader = BiliSubtitleLoader.shared
        loggedIn = loader.loggedIn
        loading = loggedIn
        failed = false
        guard loggedIn else { return }
        do {
            let result = try await loader.tracks(for: song)
            guard !Task.isCancelled else { return }
            tracks = result
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
        loading = false
    }
}
