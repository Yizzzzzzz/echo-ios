import SwiftUI

@MainActor
struct EchoChips: View {
    let items: [String]
    @Binding var selection: String
    var platforms = false
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let palette = theme.activePalette
        let coverActive = theme.coverPalette != nil
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        let selected = item == selection
                        Button(item) { selection = item }
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .padding(.horizontal, platforms ? 16 : 14)
                            .frame(height: platforms ? 36 : 32)
                            .foregroundStyle(selected ? EchoSurfaceTokens.selectedForeground(palette: palette) : .primary)
                            .background(
                                selected
                                    ? EchoSurfaceTokens.selectedBackground(palette: palette)
                                    : EchoSurfaceTokens.unselectedCapsule(coverActive: coverActive, reduceTransparency: reduceTransparency),
                                in: Capsule()
                            )
                            .echoAccessibilityStroke(in: Capsule())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(item)
                    }
                }
                .padding(.horizontal)
            }
            .onChange(of: selection) { _, value in
                withAnimation { proxy.scrollTo(value, anchor: .center) }
            }
        }
    }
}
