import SwiftUI

@MainActor
struct EchoChips: View {
    let items: [String]
    @Binding var selection: String
    var platforms = false
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        let colors = theme.current.palette
        let activeText = platforms ? colors.onSecondaryContainer : colors.onPrimaryContainer
        let activeFill = platforms ? colors.secondaryContainer : colors.primaryContainer
        let inactiveFill = platforms ? colors.surfaceContainerHigh : colors.surfaceContainerLow
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        let selected = item == selection
                        Button(item) { selection = item }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, platforms ? 18 : 16).frame(height: platforms ? 40 : 32)
                            .foregroundStyle(selected ? activeText : colors.onSurfaceVariant)
                            .background(selected ? activeFill : inactiveFill, in: Capsule())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(item)
                    }
                }.padding(.horizontal)
            }
            .onChange(of: selection) { _, value in
                withAnimation { proxy.scrollTo(value, anchor: .center) }
            }
        }
    }
}
