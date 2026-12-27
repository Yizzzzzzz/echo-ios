import SwiftUI

@MainActor
struct LyricPreferencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @EnvironmentObject private var player: AudioPlayerManager
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var primary = 24.0
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var secondary = 15.0
    @State private var measuredHeight: CGFloat = 0
    @State private var bottomInset: CGFloat = 34

    var body: some View {
        let fitted = LyricPreferencesSheetMetrics.fittedHeight(
            measured: measuredHeight, bottomInset: bottomInset,
            compactHeight: verticalSizeClass == .compact
        )
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .echoPresentedSemanticReset()
        .presentationDetents([.height(fitted), .large])
        .presentationDragIndicator(.visible)
        .presentationCompactAdaptation(horizontal: .automatic, vertical: .sheet)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { inset in
            if abs(inset - bottomInset) >= 1 { bottomInset = inset }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("调整歌词行为").font(.subheadline.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭歌词偏好")
            }
            delayControls
            VStack(spacing: 4) {
                slider("原文", $primary, LyricsTypography.primaryRange)
                slider("翻译 / 音译", $secondary, LyricsTypography.secondaryRange)
            }
            Divider()
            if player.currentSong != nil {
                NlaSongActions(nla: player.nla, quick: true, compact: true)
            } else {
                Text("请先选择歌曲").font(.caption)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        // 两种布局都测内容自然高度，避免把滚动视口高度写回 detent。
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { geometry in
            ceil(geometry.size.height)
        } action: { height in
            if abs(height - measuredHeight) >= 2 { measuredHeight = height }
        }
    }

    private var delayControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("歌词延迟").font(.caption)
                step(-1)
                Button {
                    EchoHaptics.impact(.light)
                    player.setLyricOffset(0)
                } label: {
                    VStack(spacing: 0) {
                        Text(String(format: "%+.1f s", player.lyricOffset)).monospacedDigit()
                        Text("点按重置").font(.caption2)
                    }.frame(maxWidth: .infinity, minHeight: 36)
                }.accessibilityHint("正值延后显示，负值提前显示")
                step(1)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.65).buttonStyle(.plain)
            Text(delayDetail)
                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).truncationMode(.tail)
        }
    }

    private var delayDetail: String {
        let detail = player.lyricSourceStatus.detailLineText
        guard let source = player.lyricSourceKey, abs(player.lyricDefaultOffset) > 0.001 else { return detail }
        let offsets = String(format: "%@默认 %+.1f 秒 · 单曲微调 %+.1f 秒", source.displayName,
                             player.lyricDefaultOffset, Double(player.lyricOffsetSteps) / 10)
        return offsets + " · " + detail
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        let bounded = value.lyricSize(in: range)
        return HStack {
            Text(label).font(.caption).frame(width: 64, alignment: .leading)
            Slider(value: bounded, in: range, step: 1).accessibilityLabel(label)
            Text("\(Int(bounded.wrappedValue)) pt").font(.caption).monospacedDigit()
        }.frame(minHeight: 30)
    }

    private func step(_ direction: Int) -> some View {
        let bounds = AudioPlayerManager.lyricOffsetStepRange
        return Button {
            EchoHaptics.impact(.light)
            player.adjustLyricOffset(bySteps: direction * AudioPlayerManager.lyricOffsetHalfSecondSteps)
        } label: {
            Text(direction < 0 ? "−0.5 s" : "+0.5 s")
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .disabled(direction < 0 ? player.lyricOffsetSteps <= bounds.lowerBound : player.lyricOffsetSteps >= bounds.upperBound)
        .accessibilityLabel(direction < 0 ? "歌词提前半秒" : "歌词延后半秒")
    }
}
