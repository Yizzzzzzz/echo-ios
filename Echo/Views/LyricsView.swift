import SwiftUI
import UIKit

@MainActor
struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var displayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var pageFontSize: Double = 20
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var translationFontSize: Double = 14
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurEnabled) private var inactiveBlurEnabled = true
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurRadius) private var inactiveBlurRadius: Double = 1.6
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true

    @State private var isSelectingLines = false
    @State private var selectedLineIds = Set<Int>()
    @State private var showShareSheet = false
    @State private var showEditorSheet = false
    @State private var showQuickPreferences = false

    private var displayMode: LyricDisplayMode {
        LyricDisplayMode(rawValue: displayModeRaw) ?? .bilingual
    }

    private var selectedLines: [LyricLine] {
        player.lyrics.filter { selectedLineIds.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if player.lyrics.isEmpty {
                    ContentUnavailableView {
                        Label("暂无歌词", systemImage: "text.bubble")
                    } description: {
                        Text("可点击右上角编辑或重新匹配歌词")
                    } actions: {
                        Button("编辑与匹配歌词") { showEditorSheet = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    linesList
                }

                if isSelectingLines {
                    selectionBar
                } else {
                    bottomControls
                }
            }
            .background(theme.current.palette.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isSelectingLines {
                        Button("取消") {
                            isSelectingLines = false
                            selectedLineIds.removeAll()
                        }
                    } else {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down")
                        }
                        .accessibilityLabel("返回")
                    }
                }

                if let song = player.currentSong {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(library.displaySong(song).title).font(.headline)
                            Text(library.displaySong(song).artist).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if !isSelectingLines {
                            Button {
                                displayModeRaw = displayMode.next().rawValue
                            } label: {
                                Text(displayMode.shortName)
                                    .font(.caption.weight(.bold))
                                    .frame(width: 28, height: 28)
                                    .background(theme.current.accentColor.opacity(0.16), in: Circle())
                            }
                            .accessibilityLabel("切换歌词显示模式，当前\(displayMode.displayName)")

                            Button {
                                showQuickPreferences = true
                            } label: {
                                Image(systemName: "textformat.size")
                            }
                            .accessibilityLabel("字号与歌词偏移")
                            .popover(isPresented: $showQuickPreferences, arrowEdge: .top) {
                                quickPreferencesPopover
                                    .presentationCompactAdaptation(.popover)
                            }

                            Menu {
                                Picker("显示模式", selection: $displayModeRaw) {
                                    ForEach(LyricDisplayMode.allCases) { mode in
                                        Text(mode.displayName).tag(mode.rawValue)
                                    }
                                }
                                Menu("切换歌词来源（\(player.lyricSourceLabel)）") {
                                    ForEach(LyricSourcePreference.allCases) { source in
                                        Button {
                                            player.reloadLyrics(sourceOverride: source)
                                        } label: {
                                            Text(source.isAvailable ? source.displayName : "\(source.displayName)（需镜像配置）")
                                        }
                                        .disabled(!source.isAvailable)
                                    }
                                }
                                Button {
                                    showQuickPreferences = true
                                } label: {
                                    Label("字号与歌词偏移", systemImage: "textformat.size")
                                }
                                Button {
                                    isSelectingLines = true
                                    if let idx = player.currentLyricIndex {
                                        selectedLineIds = [idx]
                                    }
                                } label: {
                                    Label("选行复制 / 分享卡", systemImage: "checkmark.circle")
                                }
                                .disabled(player.lyrics.isEmpty)

                                Button { showEditorSheet = true } label: {
                                    Label("编辑与匹配歌词", systemImage: "square.and.pencil")
                                }

                                Button { library.toggleFavorite(song) } label: {
                                    Label(
                                        library.isFavorite(song) ? "取消收藏" : "收藏歌曲",
                                        systemImage: library.isFavorite(song) ? "heart.fill" : "heart"
                                    )
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $showEditorSheet) { LyricsEditorSheet() }
            .sheet(isPresented: $showShareSheet) {
                if let song = player.currentSong {
                    let display = library.displaySong(song)
                    LyricsShareSheet(
                        songTitle: display.title,
                        songArtist: display.artist,
                        coverURL: song.coverURL,
                        selectedLines: selectedLines,
                        accentColor: theme.current.accentColor
                    )
                }
            }
        }
    }

    // MARK: - Lines List (LazyVStack + 084 动态高亮模糊 + 079 双语/音译 + 165 触觉)

    private var linesList: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 22) {
                    ForEach(player.lyrics) { line in
                        let active = player.currentLyricIndex == line.id
                        let selected = selectedLineIds.contains(line.id)
                        Button {
                            if isSelectingLines {
                                toggleSelection(line.id)
                            } else {
                                triggerSelectionHaptic()
                                player.seek(to: line.seekTime(offset: player.lyricOffset))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                if isSelectingLines {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? theme.current.accentColor : .secondary)
                                        .font(.title3)
                                }
                                VStack(spacing: 6) {
                                    primaryLyricText(line, active: active)
                                        .font(.system(size: pageFontSize, weight: active ? .bold : .medium))
                                        .multilineTextAlignment(isSelectingLines ? .leading : .center)
                                        .frame(maxWidth: .infinity, alignment: isSelectingLines ? .leading : .center)

                                    if let secondary = secondaryLineText(for: line), !secondary.isEmpty {
                                        Text(secondary)
                                            .font(.system(size: translationFontSize, weight: .regular))
                                            .foregroundStyle(active ? theme.current.accentColor.opacity(0.85) : .secondary)
                                            .multilineTextAlignment(isSelectingLines ? .leading : .center)
                                            .frame(maxWidth: .infinity, alignment: isSelectingLines ? .leading : .center)
                                    }
                                }
                            }
                            .scaleEffect(active && !isSelectingLines ? 1.04 : 1.0)
                            .opacity(active || isSelectingLines ? 1.0 : 0.56)
                            .blur(radius: (!active && !isSelectingLines && inactiveBlurEnabled) ? inactiveBlurRadius : 0)
                            .padding(.vertical, 4)
                            .padding(.horizontal, isSelectingLines ? 12 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(selected ? theme.current.accentColor.opacity(0.12) : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 48)
            }
            .onChange(of: player.currentLyricIndex, initial: true) { oldIndex, newIndex in
                guard !isSelectingLines else { return }
                if oldIndex != nil && oldIndex != newIndex {
                    triggerSelectionHaptic()
                }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(newIndex ?? 0, anchor: .center)
                }
            }
        }
    }

    private func primaryLyricText(_ line: LyricLine, active: Bool) -> Text {
        let primaryString: String
        switch displayMode {
        case .original, .bilingual:
            primaryString = line.text
        case .translation:
            primaryString = (line.translation?.isEmpty == false) ? line.translation! : line.text
        case .romanization:
            primaryString = (line.romanization?.isEmpty == false) ? line.romanization! : line.text
        }

        guard active else {
            return Text(primaryString).foregroundColor(.secondary)
        }
        let accent = theme.current.accentColor
        guard (displayMode == .original || displayMode == .bilingual), !line.words.isEmpty else {
            return Text(primaryString).foregroundColor(accent)
        }
        let time = player.currentTime - player.lyricOffset
        return line.words.reduce(Text("")) { result, word in
            let progress = word.progress(at: time)
            let color = progress == 0 ? Color.secondary : accent.opacity(0.55 + 0.45 * progress)
            return result + Text(verbatim: word.text).foregroundColor(color)
        }
    }

    private func secondaryLineText(for line: LyricLine) -> String? {
        switch displayMode {
        case .bilingual:
            if let trans = line.translation, !trans.isEmpty { return trans }
            if let roma = line.romanization, !roma.isEmpty { return roma }
            return nil
        case .original, .translation, .romanization:
            return nil
        }
    }

    // MARK: - Bottom Bars

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Text("已选 \(selectedLineIds.count) 行")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                let text = selectedLines.map(\.text).joined(separator: "\n")
                UIPasteboard.general.string = text
                isSelectingLines = false
                selectedLineIds.removeAll()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .disabled(selectedLineIds.isEmpty)

            Button {
                showShareSheet = true
            } label: {
                Label("分享卡", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedLineIds.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var quickPreferencesPopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("歌词字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(pageFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $pageFontSize, in: 14...32, step: 1)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("翻译 / 音译字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(translationFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $translationFontSize, in: 11...22, step: 1)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词偏移")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(String(format: "%+.1f 秒", player.lyricOffset))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if player.lyricOffsetSteps != 0 {
                        Button("重置") {
                            player.setLyricOffset(0)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                Stepper(
                    "微调 0.5 秒",
                    value: Binding(
                        get: { player.lyricOffsetSteps },
                        set: { player.setLyricOffset($0) }
                    ),
                    in: -600...600,
                    step: 5
                )
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private var bottomControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 40) {
                Button(action: player.previous) { Image(systemName: "backward.end.fill") }
                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying || player.isLoading ? "pause.fill" : "play.fill")
                }
                Button(action: player.next) { Image(systemName: "forward.end.fill") }
            }
            .font(.title2)
            .frame(height: 52)
        }
        .padding(.bottom, 6)
    }

    private func toggleSelection(_ id: Int) {
        triggerSelectionHaptic()
        if selectedLineIds.contains(id) {
            selectedLineIds.remove(id)
        } else {
            selectedLineIds.insert(id)
        }
    }

    private func triggerSelectionHaptic() {
        guard hapticsEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }
}
