import SwiftUI

/// 一起听入口页（107/111-118 以后实现，当前版本仅保留入口）
@MainActor
struct ListenTogetherView: View {
    var fromPlayer: Bool = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if fromPlayer {
                GeometryReader { geometry in
                    ScrollView {
                        explanation
                            .padding(.vertical)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                explanation
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EchoSurfaceTokens.level0.ignoresSafeArea())
            }
        }
        .navigationTitle("一起听")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if fromPlayer {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var explanation: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.2.wave.2")
                .font(.system(size: 48))
                .foregroundStyle(Color.primary.opacity(0.82))

            Text("一起听")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)

            Text("一起听功能以后再做，当前版本先保留入口。安卓端可正常使用一起听，iOS 端实现后将支持加入房间。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }
}
