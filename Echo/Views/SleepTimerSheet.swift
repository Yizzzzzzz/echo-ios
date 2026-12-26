import SwiftUI

@MainActor
struct SleepTimerLabel: View {
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        switch player.sleepTimer {
        case .deadline(let end):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        case .tracks(let count):
            Text(count == 1 ? "播完本首" : "剩 \(count) 首")
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        case .endOfQueue:
            Text("列表末")
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        case nil:
            Image(systemName: "timer").accessibilityLabel("睡眠定时器")
        }
    }
}

@MainActor
struct SleepTimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var minutes = 20
    @State private var tracks = 1

    var body: some View {
        NavigationStack {
            Form {
                if player.sleepTimer != nil {
                    Section {
                        LabeledContent("剩余") { SleepTimerLabel() }
                        Button("取消定时", role: .destructive) {
                            player.setSleepTimer(nil)
                            dismiss()
                        }
                    }
                    .listRowBackground(PlayerSheetCard())
                }
                Section("按时间") {
                    ForEach([15, 30, 45, 60], id: \.self) { value in
                        Button("\(value) 分钟") { start(value) }
                    }
                    Stepper("自定义 \(minutes) 分钟", value: $minutes, in: 1...720)
                    Button("\(minutes) 分钟后暂停") { start(minutes) }
                }
                .listRowBackground(PlayerSheetCard())
                Section {
                    Button("播完当前歌曲") {
                        player.setSleepTimer(.tracks(1))
                        dismiss()
                    }
                    Button("列表末停止") {
                        player.setSleepTimer(.endOfQueue)
                        dismiss()
                    }
                    Stepper("播放完 \(tracks) 首", value: $tracks, in: 1...100)
                    Button("播放完 \(tracks) 首后暂停") {
                        player.setSleepTimer(.tracks(tracks))
                        dismiss()
                    }
                } header: {
                    Text("按曲目")
                } footer: {
                    Text("从当前歌曲算起。仅自然播放结束计数，手动切歌不计。")
                }
                .listRowBackground(PlayerSheetCard())
            }
            .navigationTitle("睡眠定时器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .playerSheet()
    }

    private func start(_ value: Int) {
        player.setSleepTimer(.deadline(Date().addingTimeInterval(Double(value * 60))))
        dismiss()
    }
}
