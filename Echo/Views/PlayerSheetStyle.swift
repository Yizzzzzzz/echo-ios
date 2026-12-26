import SwiftUI

// System medium is inactive in compact height. Leave room to pull up, or
// let the sheet use only large if even a short form would be cramped.
struct CompactPlayerDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        height(available: context.maxDetentValue)
    }

    static func height(available: CGFloat) -> CGFloat? {
        guard available >= 380 else { return nil }
        return max(300, available * 0.6)
    }
}

@MainActor
struct PlayerSheetStyle: ViewModifier {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let expand: Bool

    static func detents(compact: Bool, expand: Bool) -> Set<PresentationDetent> {
        if expand { return [.large] }
        return compact ? [.custom(CompactPlayerDetent.self), .large] : [.medium, .large]
    }

    func body(content: Content) -> some View {
        content
            .echoPresentedSemanticReset()
            .scrollContentBackground(.hidden)
            // Keep the system sheet material, including native glass on iOS 26.
            .background {
                if reduceTransparency {
                    Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                }
            }
            .presentationCompactAdaptation(horizontal: .automatic, vertical: .sheet)
            .presentationDetents(Self.detents(compact: verticalSizeClass == .compact, expand: expand))
    }
}

@MainActor
struct PlayerSheetCard: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            EchoSurfaceTokens.level1
        } else {
            Rectangle().fill(.thinMaterial)
        }
    }
}

extension View {
    @MainActor
    func playerSheet(expand: Bool = false) -> some View {
        modifier(PlayerSheetStyle(expand: expand))
    }
}
