import SwiftUI
import UIKit

enum EchoGlassSettings {
    static let storageKey = "echo.liquidGlass.enabled"

    /// Devices running iOS 17+ support blur/Liquid Glass unless Reduce Transparency is enabled.
    static var deviceSupportsGlass: Bool {
        !UIAccessibility.isReduceTransparencyEnabled
    }

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: storageKey) == nil {
                return deviceSupportsGlass
            }
            return UserDefaults.standard.bool(forKey: storageKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: storageKey)
        }
    }
}

/// Wraps iOS 26 `GlassEffectContainer` with a transparent fallback for iOS 17–25,
/// and disables glass/blur when turned off in Settings or when Reduce Transparency is active.
struct EchoGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    @AppStorage(EchoGlassSettings.storageKey) private var glassEnabled = EchoGlassSettings.deviceSupportsGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if glassEnabled && !reduceTransparency {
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

    @AppStorage(EchoGlassSettings.storageKey) private var glassEnabled = EchoGlassSettings.deviceSupportsGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if glassEnabled && !reduceTransparency {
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

extension View {
    func echoGlass(cornerRadius: CGFloat = 20) -> some View {
        modifier(EchoGlassModifier(cornerRadius: cornerRadius, isCapsule: false))
    }

    func echoGlassCapsule() -> some View {
        modifier(EchoGlassModifier(cornerRadius: 0, isCapsule: true))
    }
}
