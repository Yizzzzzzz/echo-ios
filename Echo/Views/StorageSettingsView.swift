import SwiftUI

@MainActor
struct StorageSettingsView: View {
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var localMusic: LocalMusicStore
    @EnvironmentObject private var theme: ThemeManager

    @State private var cacheSize: Int64 = 0
    @State private var lyricsCacheSize: Int64 = 0
    @State private var capBytes: Int64 = CacheSizeCap.current.rawValue
    @State private var message = ""

    private var lyricsCacheDir: URL {
        let fm = FileManager.default
        return (fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("EchoLyricsCache", isDirectory: true)
    }

    var body: some View {
        Form {
            Section("占用空间") {
                LabeledContent("播放缓存", value: formatBytes(cacheSize))
                LabeledContent("已下载音乐", value: formatBytes(downloads.totalDownloadedSize))
                LabeledContent("本地导入音乐", value: formatBytes(localMusic.totalSize))
                LabeledContent("歌词缓存", value: formatBytes(lyricsCacheSize))
            }

            Section {
                Picker("播放缓存上限", selection: $capBytes) {
                    ForEach(CacheSizeCap.allCases) { cap in
                        Text(cap.displayName).tag(cap.rawValue)
                    }
                }
                .onChange(of: capBytes) { _, newValue in
                    let cap = CacheSizeCap(rawValue: newValue) ?? .gb1
                    CacheSizeCap.current = cap
                    Task {
                        await CacheStore.shared.enforceCap(cap.rawValue)
                        await refresh()
                    }
                }
            } footer: {
                Text("超出上限时将按最近最少使用（LRU）自动清理旧缓存。")
            }

            Section("清理") {
                Button("清理播放缓存", role: .destructive) {
                    Task {
                        await CacheStore.shared.clearAll()
                        message = "已清理播放缓存"
                        await refresh()
                    }
                }
                Button("清理歌词缓存", role: .destructive) {
                    clearLyricsCache()
                    message = "已清理歌词缓存"
                    Task { await refresh() }
                }
                Button("清理全部已下载音乐", role: .destructive) {
                    downloads.clearAllDownloaded()
                    message = "已清理全部已下载音乐"
                    Task { await refresh() }
                }
                Button("清理孤立文件") {
                    Task {
                        let c = await CacheStore.shared.sweepOrphans()
                        let d = downloads.sweepOrphans()
                        let l = localMusic.sweepOrphans()
                        let total = c + d + l
                        message = total > 0 ? "已清理孤立文件 \(formatBytes(total))" : "未发现孤立文件"
                        await refresh()
                    }
                }
            }

            if !message.isEmpty {
                Section {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.current.palette.background)
        .navigationTitle("存储与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    private func refresh() async {
        cacheSize = await CacheStore.shared.totalSize()
        lyricsCacheSize = directorySize(lyricsCacheDir)
    }

    private func clearLyricsCache() {
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: lyricsCacheDir, includingPropertiesForKeys: nil) {
            for url in files { try? fm.removeItem(at: url) }
        }
    }

    private func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return sum + size
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
