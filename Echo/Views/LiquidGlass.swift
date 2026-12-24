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

    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if isCapsule {
                    content
                        .glassEffect(.regular, in: .capsule)
                } else {
                    content
                        .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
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
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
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
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        } else {
            content
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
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

    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                if selected {
                    content
                        .glassEffect(.regular.tint(selectedTint).interactive(), in: .capsule)
                } else {
                    content
                        .glassEffect(.regular.interactive(), in: .capsule)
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
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                )
        } else {
            content
                .background(.ultraThinMaterial.opacity(0.01), in: Capsule())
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
        } else {
            content
        }
    }
}

struct EchoInteractiveGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.interactive(), in: .capsule)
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
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(Color(.secondarySystemBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

struct EchoTabHighlightGlassModifier<ID: Hashable & Sendable>: ViewModifier {
    let tint: Color
    let id: ID
    let namespace: Namespace.ID

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if !reduceTransparency {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content
                    .glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                    .glassEffectID(id, in: namespace)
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
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    private func solidFallback(_ content: Content) -> some View {
        content
            .background(tint, in: Capsule())
            .background(Color(.secondarySystemFill), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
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
}
