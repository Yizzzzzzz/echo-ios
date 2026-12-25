import SwiftUI

enum EchoNavigationBarStyle: Equatable, Sendable {
    case level0Visible
    case translucentMaterial
    case systemDefault

    /// 默认背景 + 浅色模式下导航栏与页面底色 level0 保持同色并可见，消除头部色差；
    /// 自定义背景时保持透明材质；深色模式默认背景保持系统默认不变。
    static func resolve(hasCustomBackground: Bool, colorScheme: ColorScheme) -> Self {
        if hasCustomBackground {
            return .translucentMaterial
        }
        return colorScheme == .light ? .level0Visible : .systemDefault
    }
}

@MainActor
private struct EchoTabNavigationBarBackgroundModifier: ViewModifier {
    @ObservedObject private var background = BackgroundSettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let style = EchoNavigationBarStyle.resolve(
            hasCustomBackground: background.customImage != nil,
            colorScheme: colorScheme
        )
        content
            .toolbarBackground(shapeStyle(for: style), for: .navigationBar)
            .toolbarBackground(visibility(for: style), for: .navigationBar)
    }

    private func shapeStyle(for style: EchoNavigationBarStyle) -> AnyShapeStyle {
        switch style {
        case .level0Visible:
            return AnyShapeStyle(EchoSurfaceTokens.level0)
        case .translucentMaterial:
            return AnyShapeStyle(Material.ultraThinMaterial)
        case .systemDefault:
            return AnyShapeStyle(Material.bar)
        }
    }

    private func visibility(for style: EchoNavigationBarStyle) -> Visibility {
        switch style {
        case .level0Visible:
            return .visible
        case .translucentMaterial, .systemDefault:
            return .automatic
        }
    }
}

extension View {
    @MainActor
    func echoTabNavigationBarBackground() -> some View {
        modifier(EchoTabNavigationBarBackgroundModifier())
    }
}
