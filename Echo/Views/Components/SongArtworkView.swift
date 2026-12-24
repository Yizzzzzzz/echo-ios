import SwiftUI
import UIKit

struct SongArtworkView: View {
    let url: URL?
    var size: CGFloat? = nil
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let size {
                artwork(side: size)
                    .frame(width: size, height: size)
            } else {
                GeometryReader { proxy in
                    artwork(side: min(proxy.size.width, proxy.size.height))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private func artwork(side: CGFloat) -> some View {
        CachedImage(url: url) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            ZStack {
                Color.secondary.opacity(0.18)
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.38))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
