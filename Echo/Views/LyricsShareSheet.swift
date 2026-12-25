import SwiftUI
import UIKit

/// 085 歌词分享卡（ImageRenderer 渲染封面 + 选中歌词 + 歌名歌手，支持 ShareLink 系统分享与复制文本）
@MainActor
struct LyricsShareSheet: View {
    let songTitle: String
    let songArtist: String
    let coverURL: URL?
    let selectedLines: [LyricLine]
    let accentColor: Color

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeManager
    @State private var artworkImage: UIImage?
    @State private var renderedImage: UIImage?
    @State private var copied = false

    private var plainText: String {
        let body = selectedLines.map { line in
            if let trans = line.translation, !trans.isEmpty {
                return "\(line.text)\n\(trans)"
            }
            return line.text
        }.joined(separator: "\n")
        return "\(body)\n\n—— \(songTitle) · \(songArtist)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    shareCardView
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = plainText
                            copied = true
                        } label: {
                            Label(copied ? "已复制文本" : "复制文本", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.echoBorderlessCapsule)

                        if let renderedImage {
                            ShareLink(
                                item: Image(uiImage: renderedImage),
                                preview: SharePreview("\(songTitle) 歌词卡片", image: Image(uiImage: renderedImage))
                            ) {
                                Label("分享卡片", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .foregroundStyle(theme.onAccentColor)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity)
                                    .background(theme.accentColor, in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .background(EchoSurfaceTokens.level0.ignoresSafeArea())
            .navigationTitle("歌词分享卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await loadArtworkAndRender()
            }
        }
        .echoPresentedSemanticReset()
    }

    private var shareCardView: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Group {
                    if let artworkImage {
                        Image(uiImage: artworkImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            accentColor.opacity(0.2)
                            Image(systemName: "music.note")
                                .font(.title2)
                                .foregroundStyle(accentColor)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(songTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(songArtist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                ForEach(selectedLines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.text)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let trans = line.translation, !trans.isEmpty {
                            Text(trans)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Text("Echo")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentColor)
            }
        }
        .padding(24)
        .frame(width: 340)
        .background(
            LinearGradient(
                colors: [accentColor.opacity(0.16), Color(.systemBackground)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private func loadArtworkAndRender() async {
        if let coverURL {
            if coverURL.isFileURL {
                artworkImage = UIImage(contentsOfFile: coverURL.path)
            } else if let (data, _) = try? await URLSession.shared.data(from: coverURL) {
                artworkImage = UIImage(data: data)
            }
        }
        renderCard()
    }

    private func renderCard() {
        let renderer = ImageRenderer(content: shareCardView)
        renderer.scale = UIScreen.main.scale
        renderedImage = renderer.uiImage
    }
}
