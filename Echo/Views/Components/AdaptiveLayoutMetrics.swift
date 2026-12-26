import SwiftUI
import UIKit

/// GeometryReader 给出的是安全区内的尺寸。只有背景需要还原完整窗口。
struct AdaptiveLayoutMetrics: Equatable {
    let contentSize: CGSize
    let surface: CGRect
    let usesLandscapePlayer: Bool
    let sidebarWidth: CGFloat
    /// 侧栏是否展示文字标签（图标左、文字右）。iPhone 横屏与 iPad 宽栏为 true，iPad 窄分屏为 false。
    let sidebarShowsLabels: Bool
    /// 是否使用紧凑横屏顶栏/底栏样式（透传给 \.compactSidebar，不回归 Discover/Search/MiniPlayerBar）。
    let compactChrome: Bool

    /// 侧栏是否仅显示图标（兼容语义：仅在有侧栏且不显示文字标签时为 true）。
    var iconsOnly: Bool { sidebarWidth > 0 && !sidebarShowsLabels }

    static let minimumTarget: CGFloat = 44
    static let settingsTabIndex: Int = 3

    init(contentSize: CGSize, insets: EdgeInsets, idiom: UIUserInterfaceIdiom,
         accessibilitySize: Bool = false) {
        self.contentSize = contentSize
        surface = Self.surfaceFrame(contentSize: contentSize, insets: insets)
        let width = contentSize.width
        // 避免竖屏手机弹出键盘后误切侧栏。分屏按窗口而非设备物理方向判断。
        let wide = width >= 500 && surface.width > surface.height
        usesLandscapePlayer = wide
        if idiom == .phone {
            sidebarShowsLabels = wide
            compactChrome = wide
            sidebarWidth = wide
                ? (accessibilitySize ? 148 : min(132, max(112, (width * 0.16).rounded())))
                : 0
        } else if width < 600 {
            sidebarShowsLabels = false
            compactChrome = false
            sidebarWidth = 0
        } else if width < 720 || (accessibilitySize && width < 960) {
            sidebarShowsLabels = false
            compactChrome = true
            sidebarWidth = 72
        } else {
            sidebarShowsLabels = true
            compactChrome = false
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

    /// 侧栏消失（转回竖屏或关闭横屏旋转）时，若停留在侧栏专属的「设置」页，自动退回上一个普通标签，防止竖屏白屏。
    static func resolvedSelection(
        selectedTab: Int,
        lastNonSettingsTab: Int,
        hasSidebar: Bool,
        hideHome: Bool
    ) -> Int {
        let candidate = (!hasSidebar && selectedTab == settingsTabIndex) ? lastNonSettingsTab : selectedTab
        let valid = (0...2).contains(candidate) || (hasSidebar && candidate == settingsTabIndex)
        return visibleSelection(valid ? candidate : 1, hideHome: hideHome)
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
