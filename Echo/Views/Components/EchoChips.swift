import SwiftUI

enum EchoChipsStyle: Equatable {
    case solid
    case glass
}

@MainActor
struct EchoChips: View {
    let items: [String]
    @Binding var selection: String
    var platforms = false
    var style: EchoChipsStyle = .solid
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var horizontalPadding: CGFloat { platforms ? 16 : 14 }
    private var chipHeight: CGFloat { platforms ? 36 : 32 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                switch style {
                case .solid:
                    solidRow
                        .padding(.horizontal)
                case .glass:
                    EchoGlassContainer(spacing: 8) {
                        glassRow
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 4)
                }
            }
            .onChange(of: selection) { _, value in
                withAnimation { proxy.scrollTo(value, anchor: .center) }
            }
        }
    }

    private var solidRow: some View {
        let palette = theme.activePalette
        return HStack(spacing: 8) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                Button(item) { selection = item }
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .padding(.horizontal, horizontalPadding)
                    .frame(height: chipHeight)
                    .foregroundStyle(selected ? EchoSurfaceTokens.selectedForeground(palette: palette) : .primary)
                    .background(
                        selected
                            ? EchoSurfaceTokens.selectedBackground(palette: palette)
                            : EchoSurfaceTokens.unselectedCapsule(coverActive: false, reduceTransparency: reduceTransparency),
                        in: Capsule()
                    )
                    .echoAccessibilityStroke(in: Capsule())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .id(item)
            }
        }
    }

    private var glassRow: some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                Button(item) { selection = item }
                    .buttonStyle(
                        EchoGlassChipButtonStyle(
                            selected: selected,
                            horizontalPadding: horizontalPadding,
                            height: chipHeight
                        )
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .id(item)
            }
        }
    }
}
