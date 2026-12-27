import SwiftUI
import UIKit

enum EchoGlassSettings {
    static let storageKey = "echo.liquidGlass.enabled"

    /// Devices running iOS 17+ support blur/Liquid Glass unless Reduce Transparency is enabled.
    static var deviceSupportsGlass: Bool {
        !UIAccessibility.isReduceTransparencyEnabled
    }

    /// 151 液态玻璃开关不做：不再读取用户存储值，支持时默认开启，仅尊重系统「降低透明度」。
    static var isEnabled: Bool {
        deviceSupportsGlass
    }
}

/// Centralized stroke modifier: 0pt in normal mode, 1pt for Increased Contrast,
/// and 0.5pt subtle highlight for dark-mode glass surfaces. Always 0pt when Reduce Transparency is on.
/// `darkGlassHighlight` is only for the pre-iOS 26 blur fallbacks that already had
/// that highlight; native iOS 26 glass never had an explicit dark stroke.
struct EchoAccessibilityStrokeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let darkGlassHighlight: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var strokeWidth: CGFloat {
        if reduceTransparency {
            return 0
        }
        let a11yWidth = EchoBorderTokens.strokeWidth(contrast: contrast, reduceTransparency: reduceTransparency)
        if a11yWidth > 0 {
            return a11yWidth
        }
        if darkGlassHighlight && colorScheme == .dark {
            return 0.5
        }
        return 0
    }

    private var strokeColor: Color {
        if contrast == .increased {
            return EchoBorderTokens.strokeColor
        }
        return EchoBorderTokens.darkGlassHighlightColor
    }

    func body(content: Content) -> some View {
        content.overlay {
            if strokeWidth > 0 {
                shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
            }
        }
    }
}

/// Wraps iOS 26 `GlassEffectContainer` with a transparent fallback for iOS 17–25,
/// and disables glass/blur when Reduce Transparency is active.
struct EchoGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: spacing) {
                    content()
                }
            } else {
                content()
            }
            #else
            content()
            #endif
        } else {
            content()
        }
    }
}

enum EchoGlassSurface: Equatable {
    case liquidGlass, material, solid

    static func resolve(reduceTransparency: Bool, supportsLiquidGlass: Bool) -> Self {
        if reduceTransparency { return .solid }
        return supportsLiquidGlass ? .liquidGlass : .material
    }

    static var supportsLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }
}

struct EchoGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isCapsule: Bool
    var capsuleFallback: Material = .ultraThin

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        switch EchoGlassSurface.resolve(reduceTransparency: reduceTransparency,
                                        supportsLiquidGlass: EchoGlassSurface.supportsLiquidGlass) {
        case .solid:
            solidFallback(content)
        case .material:
            blurFallback(content)
        case .liquidGlass:
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if isCapsule {
                    content
                        .glassEffect(.regular, in: .capsule)
                        .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
                } else {
                    content
                        .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                        .echoAccessibilityStroke(
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                            darkGlassHighlight: false
                        )
                }
            } else {
                blurFallback(content)
            }
            #else
            blurFallback(content)
            #endif
        }
    }

    @ViewBuilder
    private func blurFallback(_ content: Content) -> some View {
        if isCapsule {
            content
                .background(capsuleFallback, in: Capsule())
                .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: true)
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .echoAccessibilityStroke(
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                    darkGlassHighlight: true
                )
        }
    }

    @ViewBuilder
    private func solidFallback(_ content: Content) -> some View {
        if isCapsule {
            content
                .background(EchoSurfaceTokens.level1, in: Capsule())
        } else {
            content
                .background(EchoSurfaceTokens.level1, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

struct EchoGlassButtonCapsuleModifier: ViewModifier {
    let selected: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var selectedTint: Color {
        colorScheme == .dark ? Color.black.opacity(0.55) : Color.primary.opacity(0.12)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if selected {
                    content
                        .glassEffect(.regular.tint(selectedTint).interactive(), in: .capsule)
                        .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
                } else {
                    content
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
                }
            } else {
                blurFallback(content)
            }
            #else
            blurFallback(content)
            #endif
        } else {
            solidFallback(content)
        }
    }

    @ViewBuilder
    private func blurFallback(_ content: Content) -> some View {
        if selected {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .background(selectedTint, in: Capsule())
                .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: true)
        } else {
            content
                .background(.ultraThinMaterial.opacity(0.01), in: Capsule())
                .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
        }
    }

    @ViewBuilder
    private func solidFallback(_ content: Content) -> some View {
        if selected {
            content
                .background(
                    colorScheme == .dark ? Color.black.opacity(0.65) : Color(.secondarySystemFill),
                    in: Capsule()
                )
                .background(EchoSurfaceTokens.level1, in: Capsule())
        } else {
            content
                .background(EchoSurfaceTokens.level1, in: Capsule())
        }
    }
}

struct EchoInteractiveGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
            } else {
                blurFallback(content)
            }
            #else
            blurFallback(content)
            #endif
        } else {
            solidFallback(content)
        }
    }

    private func blurFallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: true)
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(EchoSurfaceTokens.level1, in: Capsule())
    }
}

struct EchoTabHighlightGlassModifier<ID: Hashable & Sendable>: ViewModifier {
    let tint: Color
    let id: ID
    let namespace: Namespace.ID

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                    .glassEffectID(id, in: namespace)
                    .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: false)
            } else {
                blurFallback(content)
            }
            #else
            blurFallback(content)
            #endif
        } else {
            solidFallback(content)
        }
    }

    private func blurFallback(_ content: Content) -> some View {
        content
            .background(.thinMaterial, in: Capsule())
            .background(tint, in: Capsule())
            .echoAccessibilityStroke(in: Capsule(), darkGlassHighlight: true)
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(tint, in: Capsule())
            .background(EchoSurfaceTokens.level1, in: Capsule())
    }
}

@MainActor
struct EchoCardSurfaceModifier: ViewModifier {
    @ObservedObject private var background = BackgroundSettingsStore.shared
    let cornerRadius: CGFloat
    let coverActive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if background.customImage != nil {
                    shape.fill(.ultraThinMaterial)
                } else {
                    shape.fill(EchoSurfaceTokens.card(coverActive: coverActive, reduceTransparency: reduceTransparency))
                }
            }
            .echoAccessibilityStroke(in: shape)
    }
}

/// Borderless color-difference capsule button style (replaces `.bordered`).
struct EchoBorderlessCapsuleButtonStyle: ButtonStyle {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: return 8
        case .small: return 10
        case .large: return 18
        default: return 14
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: return 4
        case .small: return 5
        case .large: return 11
        default: return 8
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let palette = theme.activePalette
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(EchoSurfaceTokens.selectedForeground(palette: palette))
            .background(EchoSurfaceTokens.selectedBackground(palette: palette), in: Capsule())
            .echoAccessibilityStroke(in: Capsule())
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.72 : 1.0))
    }
}

extension ButtonStyle where Self == EchoBorderlessCapsuleButtonStyle {
    static var echoBorderlessCapsule: EchoBorderlessCapsuleButtonStyle {
        EchoBorderlessCapsuleButtonStyle()
    }
}

@MainActor
private struct EchoPresentedSemanticResetModifier: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color.primary)
            .tint(theme.safeTintColor)
            .buttonStyle(.automatic)
    }
}

extension View {
    func echoAccessibilityStroke<S: InsettableShape>(
        in shape: S,
        darkGlassHighlight: Bool = false
    ) -> some View {
        modifier(EchoAccessibilityStrokeModifier(shape: shape, darkGlassHighlight: darkGlassHighlight))
    }

    func echoGlass(cornerRadius: CGFloat = 20) -> some View {
        modifier(EchoGlassModifier(cornerRadius: cornerRadius, isCapsule: false))
    }

    func echoGlassCapsule(fallback: Material = .ultraThin) -> some View {
        modifier(EchoGlassModifier(cornerRadius: 0, isCapsule: true, capsuleFallback: fallback))
    }

    func echoInteractiveGlassCapsule() -> some View {
        modifier(EchoInteractiveGlassCapsuleModifier())
    }

    func echoTabHighlightGlass<ID: Hashable & Sendable>(
        tint: Color,
        id: ID,
        namespace: Namespace.ID
    ) -> some View {
        modifier(EchoTabHighlightGlassModifier(tint: tint, id: id, namespace: namespace))
    }

    func echoGlassButtonCapsule(selected: Bool = false) -> some View {
        modifier(EchoGlassButtonCapsuleModifier(selected: selected))
    }

    @MainActor
    func echoCardSurface(cornerRadius: CGFloat = 14, coverActive: Bool) -> some View {
        modifier(EchoCardSurfaceModifier(cornerRadius: cornerRadius, coverActive: coverActive))
    }

    /// 重置播放器根视图 `.foregroundStyle(.white)` 与 `.buttonStyle(.plain)` 对 sheet/popover 的透传，
    /// 保留系统半透明玻璃弹窗材质，并注入高对比度安全强调色，确保浅色深字、深色浅字清晰可读。
    @MainActor
    func echoPresentedSemanticReset() -> some View {
        modifier(EchoPresentedSemanticResetModifier())
    }
}

enum EchoGlassContrast {
    /// Whether glass surfaces should fall back to an opaque solid fill for legibility.
    static func prefersSolid(reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Bool {
        reduceTransparency || contrast == .increased
    }

    /// Adaptive tint opacity for glass surfaces (prominent/selected vs subtle).
    static func tintFillOpacity(emphasized: Bool, enabled: Bool = true) -> Double {
        (emphasized ? 0.26 : 0.12) * (enabled ? 1 : 0.5)
    }

    /// Adaptive border stroke opacity matching light/dark contrast needs.
    static func strokeOpacity(
        scheme: ColorScheme,
        solid: Bool,
        emphasized: Bool = true,
        enabled: Bool = true
    ) -> Double {
        guard enabled else { return 0.16 }
        if solid { return 1 }
        if emphasized {
            return scheme == .dark ? 0.38 : 0.28
        }
        return scheme == .dark ? 0.20 : 0.12
    }

    static func strokeWidth(solid: Bool) -> CGFloat {
        solid ? 1 : 0.75
    }
}

struct EchoGlassActionButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @EnvironmentObject private var theme: ThemeManager
    var prominent = false

    static func padding(for size: ControlSize) -> CGSize {
        switch size {
        case .mini: return CGSize(width: 6, height: 3)
        case .small: return CGSize(width: 9, height: 5)
        default: return CGSize(width: 12, height: 7)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let solid = EchoGlassContrast.prefersSolid(reduceTransparency: reduce, contrast: contrast)
        let tint: Color = configuration.role == .destructive ? .red :
            (prominent ? theme.safeTintColor : .primary)
        let emphasis = configuration.role == .destructive || prominent
        let fill = tint.opacity(EchoGlassContrast.tintFillOpacity(emphasized: emphasis, enabled: enabled))
        let inset = Self.padding(for: size)
        let label = configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .opacity(enabled ? 1 : 0.42)
            .padding(.horizontal, inset.width).padding(.vertical, inset.height)
            .contentShape(Capsule())
        Group {
            if solid {
                label.background(fill, in: Capsule()).background(Color(uiColor: .systemBackground), in: Capsule())
            } else {
                #if compiler(>=6.2)
                if #available(iOS 26, *) {
                    label.glassEffect(.regular.tint(fill).interactive(enabled), in: .capsule)
                } else {
                    label.background(fill, in: Capsule()).background(.regularMaterial, in: Capsule())
                }
                #else
                label.background(fill, in: Capsule()).background(.regularMaterial, in: Capsule())
                #endif
            }
        }
        .overlay(
            Capsule().stroke(
                tint.opacity(EchoGlassContrast.strokeOpacity(scheme: scheme, solid: solid, enabled: enabled)),
                lineWidth: EchoGlassContrast.strokeWidth(solid: solid)
            )
        )
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .scaleEffect(enabled && configuration.isPressed ? 0.96 : 1)
    }
}

/// Adaptive Liquid Glass capsule button style for selectable chips (light/dark/wallpaper safe).
struct EchoGlassChipButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @EnvironmentObject private var theme: ThemeManager

    var selected: Bool
    var horizontalPadding: CGFloat = 14
    var height: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        let solid = EchoGlassContrast.prefersSolid(reduceTransparency: reduce, contrast: contrast)
        let palette = theme.activePalette
        let safeTint = theme.safeTintColor
        let selectedFill = safeTint.opacity(
            EchoGlassContrast.tintFillOpacity(emphasized: true, enabled: enabled)
        )
        let unselectedMaterialTint = Color.white.opacity(
            (scheme == .dark ? 0.08 : 0.45) * (enabled ? 1 : 0.5)
        )
        let selectedStroke = safeTint.opacity(
            EchoGlassContrast.strokeOpacity(scheme: scheme, solid: solid, emphasized: true, enabled: enabled)
        )
        let unselectedMaterialStroke = Color.primary.opacity(
            EchoGlassContrast.strokeOpacity(scheme: scheme, solid: false, emphasized: false, enabled: enabled)
        )

        let foreground: Color = (solid && selected)
            ? EchoSurfaceTokens.selectedForeground(palette: palette)
            : .primary

        let label = configuration.label
            .font(.subheadline.weight(selected ? .semibold : .medium))
            .foregroundStyle(foreground)
            .opacity(enabled ? 1 : 0.42)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .contentShape(Capsule())

        Group {
            if solid {
                label
                    .background(
                        selected
                            ? EchoSurfaceTokens.selectedBackground(palette: palette)
                            : EchoSurfaceTokens.unselectedCapsule(coverActive: false, reduceTransparency: true),
                        in: Capsule()
                    )
                    .overlay {
                        if contrast == .increased {
                            Capsule().strokeBorder(
                                selected ? selectedStroke : EchoBorderTokens.strokeColor,
                                lineWidth: EchoBorderTokens.strokeWidth(contrast: contrast, reduceTransparency: reduce)
                            )
                        }
                    }
            } else {
                #if compiler(>=6.2)
                if #available(iOS 26, *) {
                    if selected {
                        label
                            .glassEffect(.regular.tint(selectedFill).interactive(enabled), in: .capsule)
                            .overlay {
                                Capsule().strokeBorder(
                                    selectedStroke,
                                    lineWidth: EchoGlassContrast.strokeWidth(solid: false)
                                )
                            }
                    } else {
                        label
                            .glassEffect(.regular.interactive(enabled), in: .capsule)
                    }
                } else {
                    materialFallback(
                        label,
                        selectedFill: selectedFill,
                        unselectedTint: unselectedMaterialTint,
                        selectedStroke: selectedStroke,
                        unselectedStroke: unselectedMaterialStroke
                    )
                }
                #else
                materialFallback(
                    label,
                    selectedFill: selectedFill,
                    unselectedTint: unselectedMaterialTint,
                    selectedStroke: selectedStroke,
                    unselectedStroke: unselectedMaterialStroke
                )
                #endif
            }
        }
        .scaleEffect(enabled && configuration.isPressed ? 0.96 : 1)
        .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }

    private func materialFallback<Label: View>(
        _ label: Label,
        selectedFill: Color,
        unselectedTint: Color,
        selectedStroke: Color,
        unselectedStroke: Color
    ) -> some View {
        label
            .background(selected ? selectedFill : unselectedTint, in: Capsule())
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(
                    selected ? selectedStroke : unselectedStroke,
                    lineWidth: EchoGlassContrast.strokeWidth(solid: false)
                )
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.16 : 0.06), radius: 2, y: 1)
    }
}
