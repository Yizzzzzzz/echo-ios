import SwiftUI
import Combine

@MainActor
struct FlowingCoverBackground: View {
    let coverURL: URL?
    let reactive: Bool
    var initialPalette: CoverColorPalette? = nil
    var effectsSettled: Bool = true
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var palette: CoverColorPalette?
    @State private var paletteURL: URL?
    @State private var time: Float = 0
    @State private var level: Float = 0
    @State private var beat: Float = 0

    private var activePalette: CoverColorPalette? {
        (paletteURL == coverURL ? palette : nil) ?? initialPalette ?? CoverColorStore.shared.cachedPalette(for: coverURL)
    }

    private var effectsAllowed: Bool {
        !reduceMotion && phase == .active && thermalState != .serious && thermalState != .critical
    }

    private var fps: Int {
        guard effectsSettled, effectsAllowed, player.backgroundMotionReady, player.isPlaying, !player.isLoading else { return 0 }
        return lowPower || thermalState == .fair ? 12 : 20
    }

    private var tapWanted: Bool {
        // 仅门控采样布尔，绝不触碰 audioMix；过渡期间暂停采样与 Metal 渲染。
        reactive && effectsSettled && effectsAllowed && !lowPower
    }

    var body: some View {
        let resolvedPalette = activePalette
        ZStack {
            if fps > 0 {
                Rectangle()
                    .fill(.white)
                    .colorEffect(ShaderLibrary.echoCoverFlow(
                        .boundingRect, .float(time), .float(level), .float(beat),
                        .color(resolvedPalette?.backgroundTint ?? Color(white: 0.28)),
                        .color(resolvedPalette?.primary ?? Color(white: 0.46)),
                        .color(resolvedPalette?.secondary ?? Color(white: 0.55)),
                        .color(resolvedPalette?.backgroundBottomRGB.color ?? Color(white: 0.16))
                    ))
            } else {
                // Reveal the player's existing gradient without instantiating a shader.
                Color.clear
            }
        }
        .task(id: coverURL) {
            if let cached = CoverColorStore.shared.cachedPalette(for: coverURL) {
                paletteURL = coverURL
                palette = cached
                return
            }
            let next = await Self.extract(coverURL)
            guard !Task.isCancelled else { return }
            paletteURL = coverURL
            palette = next
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: DispatchQueue.main)
        ) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalState = ProcessInfo.processInfo.thermalState
        }
        .onChange(of: tapWanted, initial: true) { _, active in
            player.setReactiveBackgroundActive(active)
            if !active { level = 0; beat = 0 }
        }
        .onChange(of: fps) { _, rate in
            if rate == 0 { level = 0; beat = 0 }
        }
        .onDisappear { player.setReactiveBackgroundActive(false) }
        .task(id: fps) {
            let rate = fps
            guard rate > 0 else { return }
            // Only this leaf ticks. Freeze the time uniform while the scene is inactive.
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1.0 / Double(rate))) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                time = (time + Float(max(0, min(now - previous, 0.1)))).truncatingRemainder(dividingBy: 20 * .pi)
                previous = now
                let sample = player.backgroundAudioSample()
                level += (sample.level - level) * (sample.level > level ? 0.12 : 0.045)
                let pulse = 0.94 * sample.beat
                beat += (pulse - beat) * (pulse > beat ? 0.46 : 0.12)
            }
        }
    }

    // Independent from the optional app-wide accent color setting.
    private nonisolated static func extract(_ url: URL?) async -> CoverColorPalette? {
        guard let url, let image = await CoverImageCache.shared.image(for: url), !Task.isCancelled else { return nil }
        return CoverColorExtractor.extractPalette(from: image)
    }
}
