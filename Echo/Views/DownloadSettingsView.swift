import SwiftUI

/// 125 下载文件名模板与旁挂/嵌入歌词设置页
@MainActor
struct DownloadSettingsView: View {
    @AppStorage(DownloadNamingSettings.templateKey) private var template = DownloadNamingSettings.defaultTemplate
    @AppStorage(DownloadNamingSettings.sidecarLyricsKey) private var sidecarLyrics = true
    @AppStorage(DownloadNamingSettings.embedLyricsKey) private var embedLyrics = false
    @AppStorage(DownloadStore.wifiOnlyKey) private var wifiOnly = false
    @AppStorage(DownloadStore.notifyEnabledKey) private var notifyEnabled = false

    private let sampleSong = Song(
        platform: .netease,
        platformId: "0",
        title: "夜曲",
        artist: "周杰伦",
        album: "十一月的萧邦",
        coverURL: nil,
        duration: 226,
        raw: [:]
    )

    private let placeholders = ["{title}", "{artist}", "{album}", "{platform}"]

    private var previewFilename: String {
        let base = DownloadNamingSettings.renderBaseFilename(template: template, song: sampleSong)
        return "\(base).mp3"
    }

    var body: some View {
        List {
            Section {
                TextField("文件名模板", text: $template)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(placeholders, id: \.self) { token in
                            Button(token) {
                                template += token
                            }
                            .buttonStyle(.echoBorderlessCapsule)
                            .font(.caption.monospaced())
                        }
                    }
                    .padding(.vertical, 2)
                }

                LabeledContent("预览") {
                    Text(previewFilename)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Button("恢复默认模板（{title}-{artist}）") {
                    template = DownloadNamingSettings.defaultTemplate
                }
            } header: {
                Text("文件名模板")
            } footer: {
                Text("可用占位符：{title} 歌名、{artist} 歌手、{album} 专辑、{platform} 平台。非法路径字符将自动替换为下划线。")
            }

            Section {
                Toggle("下载完成后保存旁挂歌词（.lrc）", isOn: $sidecarLyrics)
                Toggle("尝试嵌入歌词到音频标签", isOn: $embedLyrics)
            } header: {
                Text("歌词下载")
            } footer: {
                Text("开启旁挂歌词时，下载完成后将通过歌词接口获取并写入同名 .lrc 文件到下载目录。iOS 原生无通用 ID3/FLAC 标签写入器，开启「嵌入歌词」时将自动降级为写入同名 .lrc 旁挂文件，不会假装嵌入成功。")
            }
            Section {
                Toggle("仅在 Wi-Fi 下下载", isOn: $wifiOnly)
                Toggle("下载完成或失败时发送通知", isOn: $notifyEnabled)
                    .onChange(of: notifyEnabled) { _, enabled in
                        if enabled {
                            DownloadStore.requestNotificationPermissionIfNeeded()
                        }
                    }
            } header: {
                Text("网络与通知")
            } footer: {
                Text("开启「仅在 Wi-Fi 下下载」后，蜂窝网络下新开始的下载任务会自动暂停并提示。下载队列采用持久化存储与重启自动恢复（前台队列模式，App 退至后台较久被系统挂起后，下次打开会自动续传未完成任务）。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载命名与歌词")
        .navigationBarTitleDisplayMode(.inline)
    }
}
