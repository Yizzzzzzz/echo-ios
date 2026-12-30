import SwiftUI

enum PlayerPageAutoSkipEntry: String, CaseIterable, Identifiable, Equatable, Sendable {
    case skipFailed = "播放失败时自动跳过"
    case skipDisliked = "播放时自动跳过不喜欢"

    var id: String { rawValue }
}

// MARK: - 042 / 135 / 165 播放页设置

@MainActor
struct PlayerPageSettingsView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var store = BackgroundSettingsStore.shared
    @AppStorage(EchoPlayerStorageKeys.controlSize) private var controlSizeRaw = PlayerControlSize.medium.rawValue
    @AppStorage(EchoPlayerStorageKeys.toolbarPosition) private var toolbarPositionRaw = PlayerToolbarPosition.bottom.rawValue
    @AppStorage(EchoPlayerStorageKeys.keepScreenOn) private var keepScreenOn = false
    @AppStorage(EchoPlayerStorageKeys.moodWaveEnabled) private var moodWaveEnabled = true
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true
    @AppStorage(EchoPlayerStorageKeys.mixWithOthers) private var mixWithOthers = false
    @AppStorage(EchoPlayerStorageKeys.skipDisliked) private var skipDisliked = true
    @AppStorage(EchoPlayerStorageKeys.skipFailed) private var skipFailed = true
    @State private var confirmClearDislikes = false

    var body: some View {
        List {
            Section("布局与控件") {
                Picker("控件尺寸", selection: $controlSizeRaw) {
                    ForEach(PlayerControlSize.allCases) { size in
                        Text(size.displayName).tag(size.rawValue)
                    }
                }
                Picker("工具栏位置", selection: $toolbarPositionRaw) {
                    ForEach(PlayerToolbarPosition.allCases) { pos in
                        Text(pos.displayName).tag(pos.rawValue)
                    }
                }
            }

            Section {
                if store.backdrop != .off {
                    PlayerCoverBackgroundLayer(
                        coverURL: player.currentSong.flatMap { library.displaySong($0).coverURL },
                        fallbackColors: [.indigo, .orange]
                    )
                    .frame(height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Toggle("模糊封面", isOn: $store.backdrop.blurEnabled)
                if store.backdrop.blurEnabled {
                    VStack {
                        LabeledContent("模糊强度", value: "\(Int(store.coverBlurAmount.rounded()))")
                        Slider(value: $store.coverBlurAmount, in: 0...100, step: 1)
                    }
                }
                if store.backdrop != .off {
                    VStack {
                        LabeledContent("压暗程度", value: "\(Int((store.coverBlurDarken * 100).rounded()))%")
                        Slider(value: $store.coverBlurDarken, in: 0...0.8, step: 0.05)
                    }
                }
                Toggle("动态背景", isOn: $store.backdrop.dynamicEnabled)
                Toggle("音频律动", isOn: $store.backdrop.reactiveEnabled)
            } header: {
                Text("播放页与动效")
            } footer: {
                Text("音频律动会同时开启动态背景。开启「减弱动态效果」后暂停动效，低电量模式下降低帧率。")
            }

            Section {
                Toggle("播放页屏幕常亮", isOn: $keepScreenOn)
            } footer: {
                Text("仅在全屏播放页开启时阻止自动锁屏，离开播放页后自动还原。")
            }

            Section {
                Toggle("情绪波浪进度", isOn: $moodWaveEnabled)
            } footer: {
                Text("已播段使用主题渐变，未播段带低饱和情绪色，存在高潮区间数据时自动波浪隆起。无后端音频分析数据时，未播段情绪色由本地歌词关键词粗略估算，仅作视觉参考。")
            }

            Section {
                Toggle("进度与歌词触觉反馈", isOn: $hapticsEnabled)
            } footer: {
                Text("拖动进度条或歌词逐行跨越时提供轻触觉反馈。")
            }

            Section {
                Toggle("允许与其他应用混音", isOn: $mixWithOthers)
                    .onChange(of: mixWithOthers) { _, _ in
                        player.applyAudioSessionOptions()
                    }
            } footer: {
                Text("开启后，播放音乐时不会打断其他应用的音频输出（如游戏或播客）。注意：开启混音后，系统锁屏和控制中心可能不会显示播放控制信息。")
            }

            Section {
                ForEach(PlayerPageAutoSkipEntry.allCases) { item in
                    switch item {
                    case .skipFailed:
                        Toggle(item.rawValue, isOn: $skipFailed)
                    case .skipDisliked:
                        Toggle(item.rawValue, isOn: $skipDisliked)
                    }
                }
                LabeledContent("不喜欢歌曲数", value: "\(library.dislikes.count) 首")
                Button("清空不喜欢", role: .destructive) {
                    confirmClearDislikes = true
                }
                .disabled(library.dislikes.isEmpty)
            } header: {
                Text("自动跳过")
            } footer: {
                Text("所有音源均失败后尝试下一首，连续失败 5 首后停止。单曲循环、私人 FM 和 DLNA 投屏时不自动跳过失败歌曲。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("播放页")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("清空全部不喜欢歌曲？", isPresented: $confirmClearDislikes) {
            Button("清空不喜欢", role: .destructive) {
                library.clearDislikes()
            }
        }
    }
}

// MARK: - 079 / 084 歌词设置

@MainActor
struct LyricsSettingsView: View {
    @EnvironmentObject private var player: AudioPlayerManager

    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var displayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(EchoPlayerStorageKeys.filterLyricCredits) private var filterLyricCredits = false
    @AppStorage(EchoPlayerStorageKeys.preferredLyricSource) private var preferredSourceRaw = LyricSourcePreference.qq.rawValue
    @AppStorage(EchoPlayerStorageKeys.biliSubtitleAsLyrics) private var biliSubtitleAsLyrics = true
    @AppStorage(EchoPlayerStorageKeys.biliSubtitleLanguage) private var subtitleLanguage = ""
    @AppStorage(EchoPlayerStorageKeys.biliSubtitleAiOnly) private var subtitleAI = true
    @AppStorage(EchoPlayerStorageKeys.coverLyricFontSize) private var coverFontSize: Double = 16
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var pageFontSize: Double = 24
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var translationFontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurEnabled) private var inactiveBlurEnabled = false
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurRadius) private var inactiveBlurRadius: Double = 1.6
    @State private var defaultOffsets: [LyricOffsetSourceKey: Double] = {
        var map: [LyricOffsetSourceKey: Double] = [:]
        for key in LyricOffsetSourceKey.allCases {
            map[key] = LyricDefaultOffsetStore.offset(for: key)
        }
        return map
    }()

    var body: some View {
        List {
            Section {
                Picker("优先歌词来源", selection: $preferredSourceRaw) {
                    ForEach(LyricSourcePreference.allCases) { source in
                        Text(source.displayName).tag(source.rawValue)
                    }
                }
                .onChange(of: preferredSourceRaw) { _, _ in
                    player.reloadLyrics(forceRefresh: false)
                }
                Toggle("优先逐字歌词", isOn: $player.preferWordLyrics)
                Toggle("过滤作词 / 作曲等制作人员行", isOn: $filterLyricCredits)
                    .onChange(of: filterLyricCredits) { _, _ in
                        player.reloadLyrics(forceRefresh: false)
                    }
                Picker("默认显示模式", selection: $displayModeRaw) {
                    ForEach(LyricDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode.rawValue)
                    }
                }
            } header: {
                Text("歌词来源与语言")
            } footer: {
                Text("普通歌曲优先使用 QQ 音乐 QRC 等逐字歌词。B站歌曲优先使用当前分 P 的 CC 字幕，未命中时再查找其他歌词。手动歌词优先，除非在本曲重新选择字幕。")
            }

            NlaSettingsSection(nla: player.nla)

            Section {
                Toggle("B站字幕作歌词", isOn: $biliSubtitleAsLyrics)
                Picker("默认轨道", selection: $subtitleLanguage) {
                    Text("自动（中文优先）").tag("")
                    Text("简体中文").tag("zh-Hans")
                    Text("繁體中文").tag("zh-Hant")
                    Text("自动生成中文").tag("ai-zh")
                    Text("英文").tag("en-US")
                    Text("日文").tag("ja")
                    Text("韩文").tag("ko")
                }
                .disabled(!biliSubtitleAsLyrics)
                Toggle("AI 字幕后备", isOn: $subtitleAI)
                    .disabled(!biliSubtitleAsLyrics)
            } header: {
                Text("哔哩哔哩 CC 字幕")
            } footer: {
                Text("需要登录哔哩哔哩。自动选择依次尝试中文人工、中文 AI、其他语言人工和其他语言 AI 字幕。关闭后备后只自动选择人工字幕，仍可指定 AI 轨道。")
            }
            .onChange(of: biliSubtitleAsLyrics) { _, _ in player.refreshBiliSubtitles() }
            .onChange(of: subtitleLanguage) { _, _ in player.refreshBiliSubtitles() }
            .onChange(of: subtitleAI) { _, _ in player.refreshBiliSubtitles() }

            Section {
                ForEach(LyricOffsetSourceKey.allCases) { source in
                    let value = defaultOffsets[source] ?? 0
                    Stepper(
                        value: Binding(
                            get: { defaultOffsets[source] ?? 0 },
                            set: { newVal in
                                let rounded = (newVal * 2).rounded() / 2
                                defaultOffsets[source] = rounded
                                LyricDefaultOffsetStore.setOffset(rounded, for: source)
                                player.refreshLyricOffset()
                            }
                        ),
                        in: -10.0...10.0,
                        step: 0.5
                    ) {
                        HStack {
                            Text(source.displayName)
                            Spacer()
                            Text(String(format: "%+.1f 秒", value))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            } header: {
                Text("各来源默认歌词偏移")
            } footer: {
                Text("步进 0.5 秒，正值延后歌词显示，负值提前歌词显示；与播放页单曲微调叠加生效。")
            }

            Section("字号设置") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("封面页歌词字号")
                        Spacer()
                        Text("\(Int(coverFontSize)) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $coverFontSize, in: 12...24, step: 1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("歌词页字号")
                        Spacer()
                        Text("\(Int(LyricsTypography.clamp(pageFontSize, LyricsTypography.primaryRange))) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $pageFontSize.lyricSize(in: LyricsTypography.primaryRange), in: LyricsTypography.primaryRange, step: 1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("翻译 / 音译字号")
                        Spacer()
                        Text("\(Int(LyricsTypography.clamp(translationFontSize, LyricsTypography.secondaryRange))) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $translationFontSize.lyricSize(in: LyricsTypography.secondaryRange), in: LyricsTypography.secondaryRange, step: 1)
                }
            }

            Section("非当前行模糊") {
                Toggle("开启非当前行模糊", isOn: $inactiveBlurEnabled)
                if inactiveBlurEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("模糊强度")
                            Spacer()
                            Text(String(format: "%.1f", inactiveBlurRadius))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $inactiveBlurRadius, in: 0.5...4.0, step: 0.1)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("歌词")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            LyricSourcePreference.migrateDefaultToQQIfNeeded()
        }
    }
}

// MARK: - 089 应用内浮词样式与实时预览

@MainActor
struct FloatingLyricsSettingsView: View {
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.floatingLyricsEnabled) private var enabled = false
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsFontSize) private var fontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsColor) private var colorRaw = FloatingLyricsColorPreset.accent.rawValue
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsBgOpacity) private var bgOpacity: Double = 0.72
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsPosition) private var positionRaw = FloatingLyricsPosition.bottom.rawValue

    private var colorPreset: FloatingLyricsColorPreset {
        FloatingLyricsColorPreset(rawValue: colorRaw) ?? .accent
    }

    var body: some View {
        List {
            Section {
                Toggle("开启应用内浮词", isOn: $enabled)
            } footer: {
                Text("在首页/搜索/我的页面上方悬浮显示当前播放歌词条（默认关闭）。")
            }

            Section("实时预览") {
                ZStack {
                    LinearGradient(
                        colors: [theme.current.palette.container, theme.current.palette.background],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Text("这是应用内浮词实时预览效果")
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(colorPreset.resolvedColor(accent: theme.accentColor))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.systemBackground).opacity(bgOpacity))
                        )
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }

            Section("样式") {
                Picker("显示位置", selection: $positionRaw) {
                    ForEach(FloatingLyricsPosition.allCases) { pos in
                        Text(pos.displayName).tag(pos.rawValue)
                    }
                }

                Picker("文字颜色", selection: $colorRaw) {
                    ForEach(FloatingLyricsColorPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset.rawValue)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("浮词字号")
                        Spacer()
                        Text("\(Int(fontSize)) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $fontSize, in: 12...24, step: 1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("背景透明度")
                        Spacer()
                        Text("\(Int(bgOpacity * 100))%").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $bgOpacity, in: 0...1, step: 0.05)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("悬浮与外部歌词")
        .navigationBarTitleDisplayMode(.inline)
    }
}
