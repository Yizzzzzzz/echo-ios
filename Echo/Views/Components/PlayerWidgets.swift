import SwiftUI
import AVFoundation
import Photos
import UIKit

// MARK: - 041 Marquee Text (超宽平滑滚动，减少动态效果时退化为截断)

struct MarqueeText: View {
    let text: String
    let font: Font
    var alignment: Alignment = .leading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var animationToken = UUID()

    private let spacing: CGFloat = 40

    private var shouldScroll: Bool {
        !reduceMotion && textWidth > containerWidth + 2 && containerWidth > 0
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: alignment) {
                if shouldScroll {
                    HStack(spacing: spacing) {
                        labelView
                        labelView
                    }
                    .offset(x: offset)
                } else {
                    labelView
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(width: geo.size.width, alignment: shouldScroll ? .leading : alignment)
            .clipped()
            .onAppear {
                containerWidth = geo.size.width
                restartAnimation()
            }
            .onChange(of: geo.size.width) { _, newWidth in
                containerWidth = newWidth
                restartAnimation()
            }
            .onChange(of: text) { _, _ in
                restartAnimation()
            }
        }
        .frame(height: 28)
        .background(
            labelView
                .fixedSize()
                .hidden()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                textWidth = proxy.size.width
                                restartAnimation()
                            }
                            .onChange(of: proxy.size.width) { _, newWidth in
                                textWidth = newWidth
                                restartAnimation()
                            }
                    }
                )
        )
    }

    private var labelView: some View {
        Text(text)
            .font(font)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func restartAnimation() {
        let token = UUID()
        animationToken = token
        offset = 0
        guard shouldScroll else { return }
        let distance = textWidth + spacing
        let duration = max(4.0, Double(distance) / 36.0)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard animationToken == token, shouldScroll else { return }
            withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
                offset = -distance
            }
        }
    }
}

// MARK: - 135 + 043 + 165 Mood Wave Progress Bar with Lyric Preview & Haptics

struct MoodWaveProgressBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let canSeek: Bool
    let accentColor: Color
    let songId: String?
    let lyrics: [LyricLine]
    let lyricOffset: Double
    let onSeek: (TimeInterval) -> Void

    @AppStorage(EchoPlayerStorageKeys.moodWaveEnabled) private var moodWaveEnabled = true
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isDragging = false
    @State private var dragTime: TimeInterval = 0
    @State private var lastPreviewLineId: Int?

    private var safeDuration: TimeInterval { max(duration, 1) }
    private var displayTime: TimeInterval { isDragging ? dragTime : currentTime }
    private var fraction: Double { max(0, min(1, displayTime / safeDuration)) }

    private var storedMoodData: MoodChorusData? {
        guard let songId else { return nil }
        return MoodChorusStore.load(for: songId)
    }

    private var unplayedColor: Color {
        if let data = storedMoodData, let first = data.segments.first {
            return MoodChorusStore.moodColor(for: first.mood, fallback: accentColor)
        }
        return MoodChorusStore.estimatedMoodColor(from: lyrics, fallback: accentColor)
    }

    private var previewLyricText: String? {
        guard !lyrics.isEmpty else { return nil }
        if let idx = LyricLine.activeIndex(in: lyrics, at: dragTime, offset: lyricOffset),
           lyrics.indices.contains(idx) {
            return lyrics[idx].text
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .top) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let height = geo.size.height
                    let midY = height * 0.56

                    ZStack(alignment: .leading) {
                        Canvas { context, size in
                            drawTrack(in: &context, size: size, midY: midY)
                        }

                        let thumbSize: CGFloat = isDragging ? 16 : 12
                        Circle()
                            .fill(accentColor)
                            .shadow(color: accentColor.opacity(0.35), radius: 4, y: 1)
                            .frame(width: thumbSize, height: thumbSize)
                            .position(
                                x: max(thumbSize / 2, min(width - thumbSize / 2, width * fraction)),
                                y: midY - chorusLift(at: fraction)
                            )
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDragging)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                guard canSeek else { return }
                                isDragging = true
                                let ratio = min(1, max(0, gesture.location.x / width))
                                dragTime = safeDuration * Double(ratio)
                                triggerHapticIfCrossedLine(at: dragTime)
                            }
                            .onEnded { _ in
                                if isDragging && canSeek {
                                    onSeek(dragTime)
                                }
                                isDragging = false
                                lastPreviewLineId = nil
                            }
                    )
                }
                .frame(height: 36)
                .accessibilityElement()
                .accessibilityLabel("播放进度")
                .accessibilityValue(formatTime(displayTime))
                .accessibilityAdjustableAction { direction in
                    guard canSeek else { return }
                    onSeek(min(safeDuration, max(0, displayTime + (direction == .increment ? 10 : -10))))
                }

                // 043 拖动浮层：目标时间 + 该时刻歌词行
                if isDragging {
                    VStack(spacing: 2) {
                        Text(formatTime(dragTime))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(accentColor)
                        if let line = previewLyricText, !line.isEmpty {
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .echoGlass(cornerRadius: 12)
                    .offset(y: -46)
                    .transition(.opacity)
                }
            }

            HStack {
                Text(formatTime(displayTime))
                Spacer()
                Text(formatTime(duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func drawTrack(in context: inout GraphicsContext, size: CGSize, midY: CGFloat) {
        let samples = 72
        let playedX = size.width * fraction
        let lineWidth: CGFloat = moodWaveEnabled ? 4.5 : 4.0

        var fullPath = Path()
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let x = size.width * t
            let y = midY - chorusLift(at: t)
            if i == 0 {
                fullPath.move(to: CGPoint(x: x, y: y))
            } else {
                fullPath.addLine(to: CGPoint(x: x, y: y))
            }
        }

        // 未播段：带色（真实管线情绪色或本地歌词启发式低饱和色）
        context.stroke(
            fullPath,
            with: .color(moodWaveEnabled ? unplayedColor : Color.secondary.opacity(0.24)),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )

        // 已播段：主题渐变
        var playedPath = Path()
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let clampedT = min(t, fraction)
            let x = size.width * clampedT
            let y = midY - chorusLift(at: clampedT)
            if i == 0 {
                playedPath.move(to: CGPoint(x: x, y: y))
            } else {
                playedPath.addLine(to: CGPoint(x: x, y: y))
            }
            if t >= fraction { break }
        }

        let gradient = Gradient(colors: [accentColor.opacity(0.6), accentColor])
        context.stroke(
            playedPath,
            with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: midY), endPoint: CGPoint(x: max(1, playedX), y: midY)),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    /// 仅当存在真实存储的高潮区间数据时隆起；无数据时返回 0（退化为带色普通进度条，不造假）。
    private func chorusLift(at t: Double) -> CGFloat {
        guard moodWaveEnabled, let ranges = storedMoodData?.chorusRanges, !ranges.isEmpty else {
            return 0
        }
        var lift: Double = 0
        for range in ranges where t >= range.start && t <= range.end && range.end > range.start {
            let local = (t - range.start) / (range.end - range.start)
            let bell = sin(local * .pi)
            let amplitude = max(0.2, min(1.0, range.intensity)) * 9.0
            lift = max(lift, bell * amplitude)
        }
        return CGFloat(lift)
    }

    private func triggerHapticIfCrossedLine(at time: TimeInterval) {
        guard hapticsEnabled, !lyrics.isEmpty else { return }
        let idx = LyricLine.activeIndex(in: lyrics, at: time, offset: lyricOffset)
        if idx != lastPreviewLineId {
            lastPreviewLineId = idx
            let generator = UISelectionFeedbackGenerator()
            generator.selectionChanged()
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - 043 Quality & Codec Quick Sheet

@MainActor
struct QualityQuickSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue

    var body: some View {
        NavigationStack {
            List {
                Section("切换播放音质") {
                    ForEach(AudioQuality.allCases) { quality in
                        Button {
                            playQualityRaw = quality.rawValue
                            if let song = player.currentSong {
                                player.play(song: song)
                            }
                        } label: {
                            HStack {
                                Text(quality.displayName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if playQualityRaw == quality.rawValue {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 编码规格：源 / 输出分列，仅显示已知信息，不编造未知码率
                Section("音频规格（仅显示已知信息）") {
                    if let source = player.resolvedSourceName, !source.isEmpty {
                        LabeledContent("音源", value: source)
                    }
                    if let song = player.currentSong {
                        LabeledContent("平台", value: song.platform.displayName)
                    }
                    LabeledContent("请求目标音质", value: AudioQuality.from(raw: playQualityRaw).displayName)
                    let session = AVAudioSession.sharedInstance()
                    if session.sampleRate > 0 {
                        LabeledContent("输出采样率", value: String(format: "%.1f kHz", session.sampleRate / 1000))
                    }
                    if let port = session.currentRoute.outputs.first {
                        LabeledContent("输出设备", value: port.portName)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("音质与规格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 161 Artwork Fullscreen Zoom & Save Sheet

@MainActor
struct ArtworkPreviewSheet: View {
    let url: URL?
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var loadedImage: UIImage?
    @State private var isLoading = false
    @State private var statusMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let uiImage = loadedImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    scale = max(1, min(4, lastScale * value))
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    if scale <= 1.02 { resetTransform() }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    guard scale > 1.02 else { return }
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                resetTransform()
                            }
                        }
                } else if isLoading {
                    ProgressView().tint(.white)
                } else {
                    ContentUnavailableView("暂无封面原图", systemImage: "photo")
                        .foregroundStyle(.white)
                }

                if let statusMessage {
                    VStack {
                        Spacer()
                        Text(statusMessage)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 32)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let uiImage = loadedImage {
                        ShareLink(
                            item: Image(uiImage: uiImage),
                            preview: SharePreview(title, image: Image(uiImage: uiImage))
                        ) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button {
                            Task { await saveToPhotos(uiImage) }
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        .accessibilityLabel("保存到相册")
                    }
                }
            }
            .task {
                await loadArtwork()
            }
        }
    }

    private func resetTransform() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func loadArtwork() async {
        guard let url else { return }
        if url.isFileURL {
            loadedImage = UIImage(contentsOfFile: url.path)
            return
        }
        isLoading = true
        defer { isLoading = false }
        if let (data, _) = try? await URLSession.shared.data(from: url),
           let image = UIImage(data: data) {
            loadedImage = image
        }
    }

    private func saveToPhotos(_ image: UIImage) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            showStatus("未获得相册写入权限")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            showStatus("已保存原图到相册")
        } catch {
            showStatus("保存失败：\(error.localizedDescription)")
        }
    }

    private func showStatus(_ message: String) {
        statusMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if statusMessage == message { statusMessage = nil }
        }
    }
}

// MARK: - 089 In-App Floating Lyrics Overlay

@MainActor
struct FloatingLyricsOverlay: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.floatingLyricsEnabled) private var enabled = false
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsFontSize) private var fontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsColor) private var colorRaw = FloatingLyricsColorPreset.accent.rawValue
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsBgOpacity) private var bgOpacity: Double = 0.72
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsPosition) private var positionRaw = FloatingLyricsPosition.bottom.rawValue

    private var activeText: String? {
        guard enabled, player.currentSong != nil else { return nil }
        if let idx = player.currentLyricIndex, player.lyrics.indices.contains(idx) {
            return player.lyrics[idx].text
        }
        return nil
    }

    var body: some View {
        if let text = activeText, !text.isEmpty {
            let preset = FloatingLyricsColorPreset(rawValue: colorRaw) ?? .accent
            let position = FloatingLyricsPosition(rawValue: positionRaw) ?? .bottom
            VStack {
                if position == .middle || position == .bottom { Spacer() }
                Text(text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(preset.resolvedColor(accent: theme.current.accentColor))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.systemBackground).opacity(bgOpacity))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.horizontal, 20)
                    .padding(.top, position == .top ? 12 : 0)
                    .padding(.bottom, position == .bottom ? 132 : 0)
                if position == .top || position == .middle { Spacer() }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
