import SwiftUI
import UIKit

/// GeometryReader 给出的是安全区内的尺寸。只有背景需要还原完整窗口。
struct AdaptiveLayoutMetrics: Equatable {
    let contentSize: CGSize
    let surface: CGRect
    let usesLandscapePlayer: Bool
    let sidebarWidth: CGFloat
    let iconsOnly: Bool

    static let minimumTarget: CGFloat = 44

    init(contentSize: CGSize, insets: EdgeInsets, idiom: UIUserInterfaceIdiom,
         accessibilitySize: Bool = false) {
        self.contentSize = contentSize
        surface = Self.surfaceFrame(contentSize: contentSize, insets: insets)
        let width = contentSize.width
        // 避免竖屏手机弹出键盘后误切侧栏。分屏按窗口而非设备物理方向判断。
        let wide = width >= 500 && surface.width > surface.height
        usesLandscapePlayer = wide
        if idiom == .phone {
            iconsOnly = wide
            sidebarWidth = wide ? min(72, max(60, (width * 0.085).rounded())) : 0
        } else if width < 600 {
            iconsOnly = false
            sidebarWidth = 0
        } else if width < 720 || (accessibilitySize && width < 960) {
            iconsOnly = true
            sidebarWidth = 72
        } else {
            iconsOnly = false
            sidebarWidth = accessibilitySize ? 240 : min(220, (width * 0.23).rounded())
        }
    }

    @MainActor
    init(_ geometry: GeometryProxy, accessibilitySize: Bool = false) {
        self.init(contentSize: geometry.size, insets: geometry.safeAreaInsets,
                  idiom: UIDevice.current.userInterfaceIdiom, accessibilitySize: accessibilitySize)
    }

    static func surfaceFrame(contentSize: CGSize, insets: EdgeInsets) -> CGRect {
        CGRect(x: -insets.leading, y: -insets.top,
               width: contentSize.width + insets.leading + insets.trailing,
               height: contentSize.height + insets.top + insets.bottom)
    }

    static func visibleSelection(_ tab: Int, hideHome: Bool) -> Int {
        hideHome && tab == 0 ? 1 : tab
    }
}

private enum CompactSidebarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactSidebar: Bool {
        get { self[CompactSidebarKey.self] }
        set { self[CompactSidebarKey.self] = newValue }
    }
}
