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

struct EchoGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isCapsule: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var borderColor: Color { EchoBorderTokens.glassBorderColor(for: colorScheme) }
    private var borderWidth: CGFloat { EchoBorderTokens.glassBorderWidth(for: colorScheme) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if isCapsule {
                    content
                        .glassEffect(.regular, in: .capsule)
                        .overlay {
                            if colorScheme == .light {
                                Capsule().strokeBorder(borderColor, lineWidth: borderWidth)
                            }
                        }
                } else {
                    content
                        .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                        .overlay {
                            if colorScheme == .light {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(borderColor, lineWidth: borderWidth)
                            }
                        }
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
        if isCapsule {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                )
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                )
        }
    }

    @ViewBuilder
    private func solidFallback(_ content: Content) -> some View {
        if isCapsule {
            content
                .background(Color(.secondarySystemBackground), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                )
        } else {
            content
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                )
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

    private var selectedBorderColor: Color { EchoBorderTokens.selectedGlassBorderColor(for: colorScheme) }
    private var unselectedBorderColor: Color { EchoBorderTokens.pillBorderColor(for: colorScheme) }
    private var borderWidth: CGFloat { EchoBorderTokens.glassBorderWidth(for: colorScheme) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if selected {
                    content
                        .glassEffect(.regular.tint(selectedTint).interactive(), in: .capsule)
                        .overlay {
                            if colorScheme == .light {
                                Capsule().strokeBorder(selectedBorderColor, lineWidth: borderWidth)
                            }
                        }
                } else {
                    content
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .overlay {
                            if colorScheme == .light {
                                Capsule().strokeBorder(unselectedBorderColor, lineWidth: EchoBorderTokens.pillBorderWidth(for: colorScheme))
                            }
                        }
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
                .overlay(
                    Capsule()
                        .strokeBorder(selectedBorderColor, lineWidth: borderWidth)
                )
        } else {
            content
                .background(.ultraThinMaterial.opacity(0.01), in: Capsule())
                .overlay {
                    let width = EchoBorderTokens.pillBorderWidth(for: colorScheme)
                    if width > 0 {
                        Capsule()
                            .strokeBorder(unselectedBorderColor, lineWidth: width)
                    }
                }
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
                .overlay {
                    if colorScheme == .light {
                        Capsule().strokeBorder(selectedBorderColor, lineWidth: borderWidth)
                    }
                }
        } else {
            content
                .overlay {
                    if colorScheme == .light {
                        Capsule().strokeBorder(unselectedBorderColor, lineWidth: EchoBorderTokens.pillBorderWidth(for: colorScheme))
                    }
                }
        }
    }
}

struct EchoInteractiveGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var borderColor: Color { EchoBorderTokens.glassBorderColor(for: colorScheme) }
    private var borderWidth: CGFloat { EchoBorderTokens.glassBorderWidth(for: colorScheme) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .overlay {
                        if colorScheme == .light {
                            Capsule().strokeBorder(borderColor, lineWidth: borderWidth)
                        }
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

    private func blurFallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(Color(.secondarySystemBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
    }
}

struct EchoTabHighlightGlassModifier<ID: Hashable & Sendable>: ViewModifier {
    let tint: Color
    let id: ID
    let namespace: Namespace.ID

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var borderColor: Color { EchoBorderTokens.glassBorderColor(for: colorScheme) }
    private var borderWidth: CGFloat { EchoBorderTokens.glassBorderWidth(for: colorScheme) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                    .glassEffectID(id, in: namespace)
                    .overlay {
                        if colorScheme == .light {
                            Capsule().strokeBorder(borderColor, lineWidth: borderWidth)
                        }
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

    private func blurFallback(_ content: Content) -> some View {
        content
            .background(.thinMaterial, in: Capsule())
            .background(tint, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(tint, in: Capsule())
            .background(Color(.secondarySystemFill), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
    }
}

struct EchoCardBorderModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay {
            let width = EchoBorderTokens.cardBorderWidth(for: colorScheme)
            if width > 0 {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(EchoBorderTokens.cardBorderColor(for: colorScheme), lineWidth: width)
            }
        }
    }
}

struct EchoPillBorderModifier: ViewModifier {
    let selected: Bool
    let accent: Color?
    @Environment(\.colorScheme) private var colorScheme

    private var borderColor: Color {
        if selected, let accent {
            return EchoBorderTokens.selectedPillBorderColor(accent: accent, colorScheme: colorScheme)
        }
        return EchoBorderTokens.pillBorderColor(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.overlay {
            let width = EchoBorderTokens.pillBorderWidth(for: colorScheme)
            if width > 0 {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: width)
            }
        }
    }
}

struct EchoSegmentedBorderModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isThumb: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay {
            let width = EchoBorderTokens.cardBorderWidth(for: colorScheme)
            if width > 0 {
                let color = isThumb
                    ? EchoBorderTokens.segmentedThumbBorderColor(for: colorScheme)
                    : EchoBorderTokens.segmentedTrackBorderColor(for: colorScheme)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(color, lineWidth: width)
            }
        }
    }
}

extension View {
    func echoGlass(cornerRadius: CGFloat = 20) -> some View {
        modifier(EchoGlassModifier(cornerRadius: cornerRadius, isCapsule: false))
    }

    func echoGlassCapsule() -> some View {
        modifier(EchoGlassModifier(cornerRadius: 0, isCapsule: true))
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

    func echoCardBorder(cornerRadius: CGFloat = 14) -> some View {
        modifier(EchoCardBorderModifier(cornerRadius: cornerRadius))
    }

    func echoPillBorder(selected: Bool = false, accent: Color? = nil) -> some View {
        modifier(EchoPillBorderModifier(selected: selected, accent: accent))
    }

    func echoSegmentedTrackBorder(cornerRadius: CGFloat = 12) -> some View {
        modifier(EchoSegmentedBorderModifier(cornerRadius: cornerRadius, isThumb: false))
    }

    func echoSegmentedThumbBorder(cornerRadius: CGFloat = 10) -> some View {
        modifier(EchoSegmentedBorderModifier(cornerRadius: cornerRadius, isThumb: true))
    }
}
