import SwiftUI

@MainActor
struct EchoChips: View {
    let items: [String]
    @Binding var selection: String
    var platforms = false
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        let selected = item == selection
                        Button(item) { selection = item }
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .padding(.horizontal, platforms ? 16 : 14)
                            .frame(height: platforms ? 36 : 32)
                            .foregroundStyle(selected ? theme.accentColor : .primary)
                            .background(
                                selected ? theme.accentColor.opacity(0.25) : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .echoPillBorder(selected: selected, accent: theme.accentColor)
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
