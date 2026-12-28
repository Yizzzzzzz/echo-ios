import SwiftUI

extension CredentialPlatform {
    var brandColor: Color {
        switch self {
        case .netease:
            return Color(red: 0xC7 / 255.0, green: 0x25 / 255.0, blue: 0x35 / 255.0)
        case .bilibili:
            return Color(red: 0xFB / 255.0, green: 0x72 / 255.0, blue: 0x99 / 255.0)
        case .qq:
            return Color(red: 0x31 / 255.0, green: 0xC2 / 255.0, blue: 0x7C / 255.0)
        case .kugou:
            return Color(red: 0x00 / 255.0, green: 0xA9 / 255.0, blue: 0xFF / 255.0)
        case .ximalaya:
            return Color(red: 0xF8 / 255.0, green: 0x64 / 255.0, blue: 0x42 / 255.0)
        }
    }
}

/// 平台品牌图标底板组件（对齐安卓 44dp 圆角14底板 + 25dp 矢量图标）
struct PlatformIconView: View {
    let platform: CredentialPlatform
    var containerSize: CGFloat = 44
    var cornerRadius: CGFloat = 14
    var iconSize: CGFloat = 25

    @Environment(\.colorScheme) private var colorScheme

    private var plateColor: Color {
        platform.brandColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(plateColor)
            glyph
                .frame(width: iconSize, height: iconSize)
        }
        .frame(width: containerSize, height: containerSize)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var glyph: some View {
        switch platform {
        case .netease:
            NeteaseIconShape()
                .fill(platform.brandColor)
        case .bilibili:
            BilibiliIconShape()
                .fill(platform.brandColor)
        case .qq:
            QqMusicIconShape()
                .fill(platform.brandColor)
        case .kugou:
            KugouIconShape()
                .fill(platform.brandColor, style: FillStyle(eoFill: true))
        case .ximalaya:
            Image(systemName: platform.systemImage)
                .resizable()
                .scaledToFit()
                .foregroundStyle(platform.brandColor)
        }
    }
}

/// 扫码登录页共用顶部平台标识区（PlatformQrLoginSheet 与 BiliQrLoginSheet 共用）
struct PlatformQrLoginHeaderView: View {
    let platform: CredentialPlatform
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            PlatformIconView(
                platform: platform,
                containerSize: 52,
                cornerRadius: 16,
                iconSize: 28
            )
            Text(platform.displayName)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
}

// MARK: - Platform Vector Shapes (converted from Android vector drawables)

private struct NeteaseIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / 1024
        let sy = rect.height / 1024
        let ox = rect.minX
        let oy = rect.minY
        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }
        path.move(to: pt(521.60, 53.50))
        path.addCurve(to: pt(49.90, 525.20), control1: pt(261.10, 53.50), control2: pt(49.90, 264.60))
        path.addCurve(to: pt(521.60, 996.90), control1: pt(49.90, 785.80), control2: pt(261.00, 996.90))
        path.addCurve(to: pt(993.30, 525.20), control1: pt(782.20, 996.90), control2: pt(993.30, 785.80))
        path.addCurve(to: pt(521.60, 53.50), control1: pt(993.30, 264.60), control2: pt(782.10, 53.50))
        path.closeSubpath()
        path.move(to: pt(741.90, 670.90))
        path.addCurve(to: pt(606.00, 802.40), control1: pt(722.60, 725.90), control2: pt(669.30, 778.10))
        path.addCurve(to: pt(468.00, 811.20), control1: pt(572.50, 815.60), control2: pt(504.80, 820.00))
        path.addCurve(to: pt(306.30, 411.80), control1: pt(302.40, 772.60), control2: pt(217.80, 563.10))
        path.addCurve(to: pt(443.80, 294.10), control1: pt(335.40, 361.80), control2: pt(414.60, 294.10))
        path.addCurve(to: pt(465.20, 304.50), control1: pt(450.40, 294.10), control2: pt(460.30, 299.10))
        path.addCurve(to: pt(426.70, 371.60), control1: pt(482.80, 323.80), control2: pt(474.00, 338.10))
        path.addCurve(to: pt(330.40, 549.30), control1: pt(359.60, 419.50), control2: pt(330.40, 473.40))
        path.addCurve(to: pt(399.70, 706.00), control1: pt(330.40, 610.90), control2: pt(353.50, 663.70))
        path.addCurve(to: pt(520.70, 753.30), control1: pt(437.70, 740.70), control2: pt(467.90, 752.80))
        path.addCurve(to: pt(678.00, 659.80), control1: pt(594.40, 753.30), control2: pt(647.20, 722.00))
        path.addCurve(to: pt(692.90, 575.10), control1: pt(694.50, 626.30), control2: pt(695.10, 621.80))
        path.addCurve(to: pt(674.20, 499.70), control1: pt(690.70, 532.80), control2: pt(688.50, 522.30))
        path.addCurve(to: pt(603.30, 448.60), control1: pt(658.80, 474.90), control2: pt(611.50, 440.90))
        path.addCurve(to: pt(611.60, 495.40), control1: pt(601.70, 450.80), control2: pt(604.90, 471.70))
        path.addCurve(to: pt(622.60, 549.30), control1: pt(617.70, 519.10), control2: pt(622.60, 543.30))
        path.addCurve(to: pt(546.10, 651.60), control1: pt(622.60, 593.90), control2: pt(587.90, 640.00))
        path.addCurve(to: pt(417.40, 530.00), control1: pt(475.20, 670.90), control2: pt(417.40, 616.40))
        path.addCurve(to: pt(502.10, 400.20), control1: pt(417.40, 470.10), control2: pt(447.10, 424.90))
        path.addLine(to: pt(521.90, 391.40))
        path.addLine(to: pt(519.70, 344.10))
        path.addCurve(to: pt(529.10, 280.80), control1: pt(517.00, 301.20), control2: pt(518.10, 295.20))
        path.addCurve(to: pt(637.40, 251.10), control1: pt(556.10, 247.30), control2: pt(600.00, 235.10))
        path.addCurve(to: pt(683.10, 296.20), control1: pt(659.90, 260.50), control2: pt(683.10, 283.50))
        path.addCurve(to: pt(657.80, 327.00), control1: pt(683.10, 308.80), control2: pt(668.20, 327.00))
        path.addCurve(to: pt(628.70, 315.50), control1: pt(654.00, 327.00), control2: pt(640.70, 322.10))
        path.addCurve(to: pt(579.20, 322.10), control1: pt(601.70, 301.80), control2: pt(589.70, 303.40))
        path.addCurve(to: pt(577.60, 359.00), control1: pt(572.60, 334.20), control2: pt(572.00, 340.80))
        path.addCurve(to: pt(610.60, 387.60), control1: pt(583.70, 379.30), control2: pt(586.40, 381.50))
        path.addCurve(to: pt(739.30, 502.60), control1: pt(672.70, 402.50), control2: pt(714.60, 439.80))
        path.addCurve(to: pt(741.90, 670.90), control1: pt(755.10, 543.30), control2: pt(756.80, 629.60))
        path.closeSubpath()
        path.move(to: pt(503.20, 472.10))
        path.addCurve(to: pt(470.20, 537.60), control1: pt(486.70, 482.40), control2: pt(470.20, 514.40))
        path.addCurve(to: pt(496.00, 591.20), control1: pt(470.20, 557.20), control2: pt(483.60, 584.50))
        path.addCurve(to: pt(552.70, 556.10), control1: pt(518.70, 603.60), control2: pt(552.70, 582.40))
        path.addCurve(to: pt(543.90, 502.00), control1: pt(552.70, 548.40), control2: pt(548.60, 524.10))
        path.addCurve(to: pt(503.20, 472.10), control1: pt(533.60, 458.20), control2: pt(530.00, 455.60))
        path.closeSubpath()
        return path
    }
}

private struct BilibiliIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / 1024
        let sy = rect.height / 1024
        let ox = rect.minX
        let oy = rect.minY
        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }
        path.move(to: pt(278.90, 148.20))
        path.addCurve(to: pt(326.70, 145.50), control1: pt(293.20, 140.00), control2: pt(311.50, 138.80))
        path.addCurve(to: pt(355.90, 167.10), control1: pt(338.10, 150.20), control2: pt(346.70, 159.30))
        path.addCurve(to: pt(470.20, 266.10), control1: pt(394.00, 200.00), control2: pt(431.90, 233.40))
        path.addLine(to: pt(550.60, 266.10))
        path.addCurve(to: pt(664.80, 167.10), control1: pt(588.90, 233.30), control2: pt(626.70, 200.10))
        path.addCurve(to: pt(694.10, 145.40), control1: pt(674.10, 159.30), control2: pt(682.70, 150.20))
        path.addCurve(to: pt(740.70, 147.40), control1: pt(708.80, 138.90), control2: pt(726.60, 139.80))
        path.addCurve(to: pt(769.50, 192.40), control1: pt(757.30, 156.00), control2: pt(768.80, 173.70))
        path.addCurve(to: pt(757.20, 230.20), control1: pt(770.50, 206.00), control2: pt(765.70, 219.70))
        path.addCurve(to: pt(732.30, 252.90), control1: pt(749.70, 238.50), control2: pt(740.70, 245.40))
        path.addCurve(to: pt(716.30, 266.10), control1: pt(727.00, 257.30), control2: pt(722.20, 262.40))
        path.addCurve(to: pt(787.20, 266.30), control1: pt(740.00, 266.10), control2: pt(763.60, 265.80))
        path.addCurve(to: pt(870.10, 303.50), control1: pt(818.30, 267.10), control2: pt(848.60, 280.90))
        path.addCurve(to: pt(905.60, 388.70), control1: pt(892.70, 325.70), control2: pt(905.60, 357.10))
        path.addCurve(to: pt(905.70, 714.10), control1: pt(905.70, 497.10), control2: pt(905.60, 605.60))
        path.addCurve(to: pt(902.90, 763.30), control1: pt(905.60, 730.50), control2: pt(906.50, 747.10))
        path.addCurve(to: pt(845.90, 842.70), control1: pt(896.20, 796.30), control2: pt(874.10, 824.90))
        path.addCurve(to: pt(781.20, 860.50), control1: pt(826.44, 854.60), control2: pt(804.01, 860.77))
        path.addLine(to: pt(263.30, 860.50))
        path.addCurve(to: pt(212.30, 857.60), control1: pt(246.30, 860.40), control2: pt(229.00, 861.40))
        path.addCurve(to: pt(134.50, 803.00), control1: pt(180.20, 851.10), control2: pt(152.30, 830.00))
        path.addCurve(to: pt(115.20, 736.00), control1: pt(121.64, 783.04), control2: pt(114.93, 759.74))
        path.addLine(to: pt(115.20, 414.50))
        path.addCurve(to: pt(117.70, 365.10), control1: pt(115.30, 398.00), control2: pt(114.30, 381.30))
        path.addCurve(to: pt(230.70, 266.60), control1: pt(127.90, 312.20), control2: pt(176.60, 269.00))
        path.addCurve(to: pt(304.60, 266.30), control1: pt(255.30, 265.80), control2: pt(280.00, 266.40))
        path.addCurve(to: pt(271.80, 238.50), control1: pt(293.00, 257.90), control2: pt(282.80, 247.80))
        path.addCurve(to: pt(251.30, 192.60), control1: pt(257.97, 227.40), control2: pt(250.33, 210.31))
        path.addCurve(to: pt(278.90, 148.30), control1: pt(252.00, 174.40), control2: pt(263.00, 157.00))
        path.closeSubpath()
        path.move(to: pt(265.80, 370.10))
        path.addCurve(to: pt(221.10, 410.90), control1: pt(244.80, 373.80), control2: pt(226.90, 390.40))
        path.addCurve(to: pt(218.70, 432.60), control1: pt(219.27, 417.98), control2: pt(218.46, 425.29))
        path.addCurve(to: pt(218.80, 699.80), control1: pt(218.80, 521.60), control2: pt(218.60, 610.70))
        path.addCurve(to: pt(257.90, 754.70), control1: pt(218.40, 724.00), control2: pt(235.10, 747.00))
        path.addCurve(to: pt(283.30, 757.80), control1: pt(266.00, 757.70), control2: pt(274.80, 757.70))
        path.addCurve(to: pt(742.90, 757.70), control1: pt(436.50, 757.70), control2: pt(589.70, 757.90))
        path.addCurve(to: pt(796.50, 724.40), control1: pt(765.40, 758.60), control2: pt(787.00, 744.60))
        path.addCurve(to: pt(802.00, 687.00), control1: pt(802.30, 712.80), control2: pt(802.20, 699.70))
        path.addLine(to: pt(802.00, 438.20))
        path.addCurve(to: pt(799.70, 410.90), control1: pt(802.00, 429.10), control2: pt(802.30, 419.70))
        path.addCurve(to: pt(762.80, 372.20), control1: pt(794.32, 392.83), control2: pt(780.59, 378.44))
        path.addCurve(to: pt(732.10, 369.10), control1: pt(753.00, 368.60), control2: pt(742.40, 369.20))
        path.addLine(to: pt(292.50, 369.10))
        path.addCurve(to: pt(265.90, 370.10), control1: pt(283.60, 369.10), control2: pt(274.70, 368.80))
        path.closeSubpath()
        path.move(to: pt(358.70, 455.50))
        path.addCurve(to: pt(399.70, 468.30), control1: pt(373.30, 454.00), control2: pt(388.50, 458.80))
        path.addCurve(to: pt(419.50, 510.40), control1: pt(412.10, 478.50), control2: pt(419.30, 494.40))
        path.addCurve(to: pt(419.60, 568.70), control1: pt(419.90, 529.80), control2: pt(419.60, 549.30))
        path.addCurve(to: pt(408.30, 604.60), control1: pt(419.60, 581.50), control2: pt(416.20, 594.50))
        path.addCurve(to: pt(359.80, 626.40), control1: pt(396.95, 619.72), control2: pt(378.64, 627.95))
        path.addCurve(to: pt(315.80, 598.10), control1: pt(341.29, 625.01), control2: pt(324.74, 614.36))
        path.addCurve(to: pt(308.60, 559.50), control1: pt(309.00, 586.40), control2: pt(308.40, 572.60))
        path.addCurve(to: pt(309.50, 502.90), control1: pt(309.00, 540.70), control2: pt(307.60, 521.70))
        path.addCurve(to: pt(358.80, 455.40), control1: pt(312.98, 477.58), control2: pt(333.36, 457.94))
        path.closeSubpath()
        path.move(to: pt(651.20, 455.50))
        path.addCurve(to: pt(693.04, 468.84), control1: pt(666.39, 453.97), control2: pt(681.54, 458.80))
        path.addCurve(to: pt(711.90, 508.50), control1: pt(704.54, 478.88), control2: pt(711.37, 493.24))
        path.addCurve(to: pt(712.30, 563.20), control1: pt(712.70, 526.70), control2: pt(712.00, 545.00))
        path.addCurve(to: pt(703.80, 600.30), control1: pt(712.40, 576.00), control2: pt(710.90, 589.30))
        path.addCurve(to: pt(653.60, 626.40), control1: pt(693.60, 617.30), control2: pt(673.50, 627.80))
        path.addCurve(to: pt(610.20, 601.40), control1: pt(635.96, 625.52), control2: pt(619.81, 616.22))
        path.addCurve(to: pt(601.10, 561.30), control1: pt(602.30, 589.60), control2: pt(600.70, 575.10))
        path.addCurve(to: pt(601.70, 505.10), control1: pt(601.50, 542.60), control2: pt(600.40, 523.80))
        path.addCurve(to: pt(651.10, 455.40), control1: pt(603.50, 479.50), control2: pt(625.60, 457.60))
        path.closeSubpath()
        return path
    }
}

private struct QqMusicIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / 1024
        let sy = rect.height / 1024
        let ox = rect.minX
        let oy = rect.minY
        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }
        path.move(to: pt(630.00, 137.30))
        path.addCurve(to: pt(523.80, 167.60), control1: pt(594.70, 147.50), control2: pt(559.60, 159.20))
        path.addCurve(to: pt(400.20, 181.10), control1: pt(483.40, 177.10), control2: pt(441.80, 181.60))
        path.addCurve(to: pt(363.10, 183.10), control1: pt(387.80, 180.75), control2: pt(375.39, 181.42))
        path.addCurve(to: pt(344.10, 206.20), control1: pt(351.57, 184.41), control2: pt(343.16, 194.63))
        path.addCurve(to: pt(347.80, 216.40), control1: pt(344.44, 209.86), control2: pt(345.71, 213.37))
        path.addCurve(to: pt(407.40, 318.40), control1: pt(367.30, 251.10), control2: pt(387.50, 285.00))
        path.addCurve(to: pt(458.60, 407.40), control1: pt(424.30, 347.90), control2: pt(440.70, 377.80))
        path.addCurve(to: pt(523.30, 517.00), control1: pt(479.80, 444.10), control2: pt(501.90, 480.30))
        path.addCurve(to: pt(533.50, 537.20), control1: pt(526.90, 522.90), control2: pt(529.40, 529.00))
        path.addCurve(to: pt(502.60, 534.40), control1: pt(521.20, 535.90), control2: pt(512.00, 534.90))
        path.addCurve(to: pt(423.20, 547.10), control1: pt(475.52, 532.66), control2: pt(448.39, 537.00))
        path.addCurve(to: pt(324.90, 640.70), control1: pt(378.77, 563.15), control2: pt(343.11, 597.11))
        path.addCurve(to: pt(318.50, 714.40), control1: pt(315.40, 664.00), control2: pt(313.10, 689.70))
        path.addCurve(to: pt(415.00, 820.90), control1: pt(329.50, 764.50), control2: pt(366.22, 805.03))
        path.addCurve(to: pt(455.20, 833.70), control1: pt(427.50, 827.60), control2: pt(441.10, 831.90))
        path.addCurve(to: pt(530.50, 830.40), control1: pt(480.30, 836.40), control2: pt(505.70, 835.20))
        path.addCurve(to: pt(581.70, 812.80), control1: pt(548.00, 826.00), control2: pt(565.20, 820.20))
        path.addCurve(to: pt(650.50, 749.10), control1: pt(610.47, 798.90), control2: pt(634.43, 776.72))
        path.addCurve(to: pt(653.60, 624.90), control1: pt(673.08, 711.06), control2: pt(674.25, 664.02))
        path.addCurve(to: pt(616.00, 560.10), control1: pt(642.10, 602.70), control2: pt(628.00, 581.50))
        path.addCurve(to: pt(566.60, 474.40), control1: pt(599.60, 531.50), control2: pt(583.20, 503.00))
        path.addCurve(to: pt(501.90, 363.30), control1: pt(545.10, 437.20), control2: pt(523.30, 400.20))
        path.addCurve(to: pt(488.80, 337.80), control1: pt(497.17, 354.99), control2: pt(492.80, 346.48))
        path.addCurve(to: pt(698.90, 108.30), control1: pt(582.98, 287.53), control2: pt(657.12, 206.54))
        path.addLine(to: pt(701.70, 110.10))
        path.addCurve(to: pt(710.40, 163.70), control1: pt(704.80, 127.90), control2: pt(708.40, 145.50))
        path.addCurve(to: pt(719.60, 181.00), control1: pt(710.39, 170.64), control2: pt(713.84, 177.13))
        path.addCurve(to: pt(859.90, 392.10), control1: pt(789.26, 233.13), control2: pt(838.82, 307.69))
        path.addCurve(to: pt(868.90, 517.50), control1: pt(869.60, 433.20), control2: pt(872.70, 475.60))
        path.addCurve(to: pt(849.40, 612.10), control1: pt(866.81, 549.78), control2: pt(860.24, 581.62))
        path.addCurve(to: pt(815.60, 684.00), control1: pt(840.22, 637.00), control2: pt(828.92, 661.05))
        path.addCurve(to: pt(718.10, 793.20), control1: pt(790.65, 726.50), control2: pt(757.51, 763.61))
        path.addCurve(to: pt(636.20, 839.80), control1: pt(692.73, 811.91), control2: pt(665.24, 827.55))
        path.addCurve(to: pt(538.20, 866.80), control1: pt(604.87, 853.09), control2: pt(571.92, 862.17))
        path.addCurve(to: pt(435.80, 866.80), control1: pt(504.21, 871.24), control2: pt(469.79, 871.24))
        path.addCurve(to: pt(313.20, 829.10), control1: pt(393.01, 861.65), control2: pt(351.49, 848.88))
        path.addCurve(to: pt(139.10, 650.60), control1: pt(237.32, 790.09), control2: pt(176.20, 727.43))
        path.addCurve(to: pt(108.90, 553.90), control1: pt(124.07, 620.13), control2: pt(113.88, 587.51))
        path.addCurve(to: pt(102.40, 484.90), control1: pt(105.09, 531.08), control2: pt(102.92, 508.03))
        path.addCurve(to: pt(197.60, 234.50), control1: pt(103.29, 392.76), control2: pt(137.05, 303.96))
        path.addCurve(to: pt(321.50, 140.80), control1: pt(231.65, 194.68), control2: pt(273.92, 162.72))
        path.addCurve(to: pt(391.10, 115.30), control1: pt(344.10, 130.80), control2: pt(367.40, 122.30))
        path.addCurve(to: pt(525.50, 104.60), control1: pt(434.79, 103.09), control2: pt(480.43, 99.45))
        path.addCurve(to: pt(592.80, 118.10), control1: pt(548.23, 107.48), control2: pt(570.72, 111.99))
        path.addCurve(to: pt(621.50, 127.30), control1: pt(602.50, 120.60), control2: pt(612.20, 123.60))
        path.addCurve(to: pt(629.90, 132.10), control1: pt(624.40, 128.70), control2: pt(627.20, 130.40))
        path.addLine(to: pt(629.90, 137.20))
        path.closeSubpath()
        return path
    }
}

private struct KugouIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / 24
        let sy = rect.height / 24
        let ox = rect.minX
        let oy = rect.minY
        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }
        path.move(to: pt(12.00, 1.00))
        path.addCurve(to: pt(1.00, 12.00), control1: pt(5.92, 1.00), control2: pt(1.00, 5.92))
        path.addCurve(to: pt(12.00, 23.00), control1: pt(1.00, 18.08), control2: pt(5.92, 23.00))
        path.addCurve(to: pt(23.00, 12.00), control1: pt(18.08, 23.00), control2: pt(23.00, 18.08))
        path.addCurve(to: pt(12.00, 1.00), control1: pt(23.00, 5.92), control2: pt(18.08, 1.00))
        path.closeSubpath()
        path.move(to: pt(7.20, 7.00))
        path.addCurve(to: pt(8.50, 5.70), control1: pt(7.20, 6.28), control2: pt(7.78, 5.70))
        path.addCurve(to: pt(9.80, 7.00), control1: pt(9.22, 5.70), control2: pt(9.80, 6.28))
        path.addLine(to: pt(9.80, 10.60))
        path.addLine(to: pt(14.80, 6.10))
        path.addCurve(to: pt(16.52, 6.27), control1: pt(15.33, 5.70), control2: pt(16.08, 5.78))
        path.addCurve(to: pt(16.50, 8.00), control1: pt(16.96, 6.77), control2: pt(16.95, 7.52))
        path.addLine(to: pt(12.30, 11.80))
        path.addLine(to: pt(16.70, 16.20))
        path.addCurve(to: pt(16.61, 17.91), control1: pt(17.11, 16.71), control2: pt(17.07, 17.45))
        path.addCurve(to: pt(14.90, 18.00), control1: pt(16.15, 18.37), control2: pt(15.41, 18.41))
        path.addLine(to: pt(9.80, 12.90))
        path.addLine(to: pt(9.80, 17.00))
        path.addCurve(to: pt(8.50, 18.30), control1: pt(9.80, 17.72), control2: pt(9.22, 18.30))
        path.addCurve(to: pt(7.20, 17.00), control1: pt(7.78, 18.30), control2: pt(7.20, 17.72))
        path.closeSubpath()
        return path
    }
}
