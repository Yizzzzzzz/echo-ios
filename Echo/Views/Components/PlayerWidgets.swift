import SwiftUI
import AVFoundation
import Photos
import UIKit

// MARK: - 041 Marquee Text (超宽平滑滚动，减少动态效果时退化为截断)

struct MarqueeText: View {
    let text: String
    let font: Font
    var alignment: Alignment = .leading
    var isActive: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var animationToken = UUID()

    private let spacing: CGFloat = 40

    private var shouldScroll: Bool {
        isActive && !reduceMotion && textWidth > containerWidth + 2 && containerWidth > 0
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
            .onChange(of: isActive) { _, _ in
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

// MARK: - 135 + 043 + 165 Mood Swell & Thin Progress Bar with Elapsed/-Remaining, Lyric Preview & Haptics

/// 封面和歌词页共用播放器发布的快照，进度更新只刷新叶视图。
@MainActor
struct PlayerProgressBarLeaf: View {
    let isActive: Bool
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var progress: PlaybackProgress
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        let songId = player.currentSong?.id
        MoodWaveProgressBar(
            currentTime: progress.currentTime,
            duration: progress.duration,
            canSeek: player.canSeek,
            songId: songId,
            moodChorusData: player.moodChorusData,
            lyrics: player.lyrics,
            lyricOffset: player.lyricOffset,
            isPlaying: isActive && player.isPlaying,
            harmonizeColor: theme.accentColor,
            onSeek: { time in
                guard player.currentSong?.id == songId else { return }
                player.seek(to: time)
            }
        )
        .id(songId)
    }
}

@MainActor
private struct MoodWaveProgressBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let canSeek: Bool
    let songId: String?
    let moodChorusData: MoodChorusData?
    let lyrics: [LyricLine]
    let lyricOffset: Double
    let isPlaying: Bool
    let harmonizeColor: Color
    let onSeek: (TimeInterval) -> Void

    @AppStorage(EchoPlayerStorageKeys.moodWaveEnabled) private var moodWaveEnabled = true
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    @State private var isDragging = false
    @State private var dragTime: TimeInterval = 0
    @State private var lastPreviewLineId: Int?
    @State private var renderCache = MoodProgressBarRenderCache()

    private var safeDuration: TimeInterval { max(duration, 1) }
    private var displayTime: TimeInterval { isDragging ? dragTime : currentTime }
    private var fraction: Double { max(0, min(1, displayTime / safeDuration)) }
    private var remainingTime: TimeInterval { max(0, duration - displayTime) }

    private var previewLyricText: String? {
        guard !lyrics.isEmpty else { return nil }
        if let idx = LyricLine.activeIndex(in: lyrics, at: dragTime, offset: lyricOffset),
           lyrics.indices.contains(idx) {
            return lyrics[idx].text
        }
        return nil
    }

    private static func wavePhase(at date: Date) -> Double {
        let cycleSeconds = 2.0
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycleSeconds)
        let positive = raw < 0 ? raw + cycleSeconds : raw
        return (positive / cycleSeconds) * 2.0 * .pi
    }

    var body: some View {
        let harmonizeRGBA = MoodRGBA(swiftUIColor: harmonizeColor, userInterfaceStyle: .dark)
        let resolved = renderCache.resolveModel(
            songId: songId,
            data: moodChorusData,
            duration: duration,
            harmonize: harmonizeRGBA,
            isDragging: isDragging,
            enabled: moodWaveEnabled
        )
        let rippleActive = moodWaveEnabled
            && isPlaying
            && !isDragging
            && !reduceMotion
            && resolved.track != nil
            && resolved.ink != nil
            && !(resolved.track?.swell.isStillAt(fraction) ?? true)

        VStack(spacing: 6) {
            ZStack(alignment: .top) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let trackHeight: CGFloat = isDragging ? 7 : 4

                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !rippleActive)) { timeline in
                        let phase = rippleActive ? Self.wavePhase(at: timeline.date) : 0
                        MoodProgressCanvasView(
                            trackThickness: trackHeight,
                            fraction: fraction,
                            displayScale: displayScale,
                            moodWaveEnabled: moodWaveEnabled,
                            isDragging: isDragging,
                            rippleActive: rippleActive,
                            phase: phase,
                            swellTrack: resolved.track,
                            progressInk: resolved.ink,
                            cache: renderCache
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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
                .frame(height: 24)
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
                            .foregroundStyle(.white)
                        if let line = previewLyricText, !line.isEmpty {
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .playerDarkLiquidGlass(cornerRadius: 12)
                    .offset(y: -44)
                    .transition(.opacity)
                }
            }

            HStack {
                Text(formatTime(displayTime))
                Spacer()
                Text("-\(formatTime(remainingTime))")
            }
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(Color.white.opacity(0.68))
        }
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
        guard seconds >= 0, let total = Int(exactly: seconds.rounded(.down)) else { return "0:00" }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct MoodProgressCanvasView: View, Animatable {
    var trackThickness: CGFloat
    let fraction: Double
    let displayScale: CGFloat
    let moodWaveEnabled: Bool
    let isDragging: Bool
    let rippleActive: Bool
    let phase: Double
    let swellTrack: SwellTrack?
    let progressInk: ProgressInk?
    let cache: MoodProgressBarRenderCache

    var animatableData: CGFloat {
        get { trackThickness }
        set { trackThickness = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let width = max(1, size.width)
            let centerY = size.height / 2
            let clampedFraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
            let half = max(1, trackThickness / 2)
            let baseActiveColor = Color.white.opacity(isDragging ? 1.0 : 0.92)
            let baseInactiveColor = Color.white.opacity(0.24)

            guard moodWaveEnabled, let swellTrack else {
                // 开关关闭或无副歌数据时绘制普通圆角细条
                let fullRect = CGRect(x: 0, y: centerY - half, width: width, height: trackThickness)
                let fullPath = Path(roundedRect: fullRect, cornerRadius: half, style: .continuous)
                context.fill(fullPath, with: .color(baseInactiveColor))

                let activeWidth = min(width, max(trackThickness, width * CGFloat(clampedFraction)))
                let activeRect = CGRect(x: 0, y: centerY - half, width: activeWidth, height: trackThickness)
                let activePath = Path(roundedRect: activeRect, cornerRadius: half, style: .continuous)
                context.fill(activePath, with: .color(baseActiveColor))
                return
            }

            let contourPath = cache.contourPath(
                track: swellTrack,
                width: width,
                y: centerY,
                half: half,
                lift: SwellTrack.flatSwellHalfHeight,
                progress: clampedFraction,
                phase: phase,
                rippleActive: rippleActive
            )

            let scale = max(1, displayScale)
            let rawProgressX = width * CGFloat(clampedFraction)
            let splitX = min(width, max(0, (rawProgressX * scale).rounded() / scale))

            let playedShading: GraphicsContext.Shading
            let unplayedShading: GraphicsContext.Shading
            if let progressInk {
                let stops = cache.gradientStops(
                    ink: progressInk,
                    width: width,
                    shoulderWidth: ProgressInk.chorusShoulder
                )
                if stops.played.count >= 2 {
                    playedShading = .linearGradient(
                        Gradient(stops: stops.played),
                        startPoint: CGPoint(x: 0, y: centerY),
                        endPoint: CGPoint(x: width, y: centerY)
                    )
                } else {
                    playedShading = .color(baseActiveColor)
                }
                if stops.unplayed.count >= 2 {
                    unplayedShading = .linearGradient(
                        Gradient(stops: stops.unplayed),
                        startPoint: CGPoint(x: 0, y: centerY),
                        endPoint: CGPoint(x: width, y: centerY)
                    )
                } else {
                    unplayedShading = .color(baseInactiveColor)
                }
            } else {
                playedShading = .color(baseActiveColor)
                unplayedShading = .color(baseInactiveColor)
            }

            if splitX > 0 {
                var leftContext = context
                leftContext.clip(to: Path(CGRect(x: 0, y: 0, width: splitX, height: size.height)))
                leftContext.fill(contourPath, with: playedShading)
            }

            if splitX < width {
                var rightContext = context
                rightContext.clip(to: Path(CGRect(x: splitX, y: 0, width: width - splitX, height: size.height)))
                rightContext.fill(contourPath, with: unplayedShading)
            }
        }
    }
}

// MARK: - Player Dark Translucent Liquid Glass Surfaces

private struct PlayerDarkLiquidGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isCapsule: Bool
    let isInteractive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if isCapsule {
                    if isInteractive {
                        content
                            .glassEffect(.regular.tint(Color.black.opacity(0.32)).interactive(), in: .capsule)
                            .shadow(color: .black.opacity(0.26), radius: 16, y: 8)
                    } else {
                        content
                            .glassEffect(.regular.tint(Color.black.opacity(0.32)), in: .capsule)
                            .shadow(color: .black.opacity(0.26), radius: 16, y: 8)
                    }
                } else {
                    if isInteractive {
                        content
                            .glassEffect(.regular.tint(Color.black.opacity(0.38)).interactive(), in: .rect(cornerRadius: cornerRadius))
                            .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                    } else {
                        content
                            .glassEffect(.regular.tint(Color.black.opacity(0.38)), in: .rect(cornerRadius: cornerRadius))
                            .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                    }
                }
            } else {
                blurFallback(content)
            }
            #else
            blurFallback(content)
            #endif
        } else {
            solidFallback(content)
        }
    }

    @ViewBuilder
    private func blurFallback(_ content: Content) -> some View {
        if isCapsule {
            content
                .background(
                    ZStack {
                        Capsule(style: .continuous).fill(.ultraThinMaterial)
                        Capsule(style: .continuous).fill(Color.black.opacity(0.36))
                    }
                )
                .shadow(color: .black.opacity(0.26), radius: 16, y: 8)
        } else {
            content
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color.black.opacity(0.42))
                    }
                )
                .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        }
    }

    @ViewBuilder
    private func solidFallback(_ content: Content) -> some View {
        if isCapsule {
            content
                .background(Color.black.opacity(0.68), in: Capsule(style: .continuous))
                .shadow(color: .black.opacity(0.26), radius: 16, y: 8)
        } else {
            content
                .background(Color.black.opacity(0.74), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        }
    }
}

extension View {
    func playerDarkLiquidGlassCapsule(interactive: Bool = true) -> some View {
        modifier(PlayerDarkLiquidGlassModifier(cornerRadius: 0, isCapsule: true, isInteractive: interactive))
    }

    func playerDarkLiquidGlass(cornerRadius: CGFloat = 14, interactive: Bool = false) -> some View {
        modifier(PlayerDarkLiquidGlassModifier(cornerRadius: cornerRadius, isCapsule: false, isInteractive: interactive))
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
        .echoPresentedSemanticReset()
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
        isLoading = true
        defer { isLoading = false }
        let image = await CoverImageCache.shared.image(for: url)
        if !Task.isCancelled { loadedImage = image }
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
    @EnvironmentObject private var progress: PlaybackProgress
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.floatingLyricsEnabled) private var enabled = false
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsFontSize) private var fontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsColor) private var colorRaw = FloatingLyricsColorPreset.accent.rawValue
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsBgOpacity) private var bgOpacity: Double = 0.72
    @AppStorage(EchoPlayerStorageKeys.floatingLyricsPosition) private var positionRaw = FloatingLyricsPosition.bottom.rawValue

    private var activeText: String? {
        guard enabled, player.currentSong != nil else { return nil }
        if let idx = progress.currentLyricIndex, player.lyrics.indices.contains(idx) {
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
                    .foregroundStyle(preset.resolvedColor(accent: theme.accentColor))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.systemBackground).opacity(bgOpacity))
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
