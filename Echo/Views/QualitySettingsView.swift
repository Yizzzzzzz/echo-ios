import SwiftUI

@MainActor
struct QualitySettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var network = NetworkPathObserver.shared
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue
    @AppStorage(QualitySettings.downloadQualityKey) private var downloadQualityRaw = AudioQuality.high.rawValue
    @AppStorage(QualitySettings.cellularDowngradeKey) private var cellularDowngrade = true

    private var selectedPlayQuality: AudioQuality {
        AudioQuality(rawValue: playQualityRaw) ?? .high
    }

    private var effectivePlayQuality: AudioQuality {
        (cellularDowngrade && network.isCellularOnly) ? selectedPlayQuality.downgraded : selectedPlayQuality
    }

    var body: some View {
        Form {
            Section {
                Picker("在线播放音质", selection: $playQualityRaw) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality.rawValue)
                    }
                }
                Picker("下载默认音质", selection: $downloadQualityRaw) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality.rawValue)
                    }
                }
            } footer: {
                Text("实际音质取决于音源支持情况；当所选音质不可用时会自动降级至可用音质。")
            }

            Section {
                Toggle("移动网络自动降档", isOn: $cellularDowngrade)
                LabeledContent("当前网络") {
                    Text(network.isCellularOnly ? "蜂窝移动网络" : (network.isOnWifi ? "Wi-Fi" : "其他/离线"))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("当前生效播放音质") {
                    let downgraded = cellularDowngrade && network.isCellularOnly && effectivePlayQuality != selectedPlayQuality
                    Text(downgraded ? "\(effectivePlayQuality.displayName)（已降档）" : effectivePlayQuality.displayName)
                        .foregroundStyle(downgraded ? .orange : .secondary)
                }
            } header: {
                Text("移动网络省流")
            } footer: {
                Text("开启后，使用蜂窝网络播放时自动将播放音质降低一档（无损 → 高品，高品 → 标准）。")
            }
        }
        .navigationTitle("音质设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
