import SwiftUI

@MainActor
struct QualitySettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue
    @AppStorage(QualitySettings.downloadQualityKey) private var downloadQualityRaw = AudioQuality.high.rawValue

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
        }
        .scrollContentBackground(.hidden)
        .background(theme.current.palette.background)
        .navigationTitle("音质设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
