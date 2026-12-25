import SwiftUI

enum EchoNavigationBarStyle: Equatable, Sendable {
    /// 默认背景 + 浅色模式：保留导航栏通透玻璃/液态玻璃模糊效果，
    /// 配合页面 level0 通铺底色，静止时与底色一致，滚动经过内容时可见模糊通透感。
    case lightTranslucentGlass
    /// 默认背景 + 浅色模式 + 开启「降低透明度」：回退为不透明 level0。
    case lightOpaqueFallback
    /// 自定义背景：导航栏透明起始，滚动时保持超薄玻璃材质，不遮挡背景图。
    case translucentMaterial
    /// 深色模式默认背景：保持系统默认不变。
    case systemDefault

    static func resolve(
        hasCustomBackground: Bool,
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) -> Self {
        if hasCustomBackground {
            return .translucentMaterial
        }
        guard colorScheme == .light else {
            return .systemDefault
        }
        return reduceTransparency ? .lightOpaqueFallback : .lightTranslucentGlass
    }

    /// 导航栏背景是否保持玻璃通透（不强制实色遮挡）。
    var preservesTranslucency: Bool {
        self != .lightOpaqueFallback
    }

    /// 导航栏背景显隐：始终 `.automatic`，静止时透明透出页面底色/自定义背景，
    /// 滚动经过内容时平滑显现模糊玻璃质感。
    var toolbarVisibility: Visibility {
        .automatic
    }

    /// iOS 26 液态玻璃顶部滚动边缘是否使用柔和模糊。
    var usesSoftScrollEdge: Bool {
        switch self {
        case .lightTranslucentGlass, .translucentMaterial:
            return true
        case .lightOpaqueFallback, .systemDefault:
            return false
        }
    }
}

@MainActor
private struct EchoTabNavigationBarBackgroundModifier: ViewModifier {
    @ObservedObject private var background = BackgroundSettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let style = EchoNavigationBarStyle.resolve(
            hasCustomBackground: background.customImage != nil,
            colorScheme: colorScheme,
            reduceTransparency: reduceTransparency
        )
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            let edgeStyle: ScrollEdgeEffectStyle? = style.usesSoftScrollEdge ? .soft : nil
            content
                .toolbarBackground(style.toolbarVisibility, for: .navigationBar)
                .scrollEdgeEffectStyle(edgeStyle, for: .top)
        } else {
            legacyBody(content: content, style: style)
        }
        #else
        legacyBody(content: content, style: style)
        #endif
    }

    private func legacyBody(content: Content, style: EchoNavigationBarStyle) -> some View {
        content
            .toolbarBackground(shapeStyle(for: style), for: .navigationBar)
            .toolbarBackground(style.toolbarVisibility, for: .navigationBar)
    }

    private func shapeStyle(for style: EchoNavigationBarStyle) -> AnyShapeStyle {
        switch style {
        case .lightTranslucentGlass, .translucentMaterial:
            return AnyShapeStyle(Material.ultraThinMaterial)
        case .lightOpaqueFallback:
            return AnyShapeStyle(EchoSurfaceTokens.level0)
        case .systemDefault:
            return AnyShapeStyle(Material.bar)
        }
    }
}

extension View {
    @MainActor
    func echoTabNavigationBarBackground() -> some View {
        modifier(EchoTabNavigationBarBackgroundModifier())
    }
}
