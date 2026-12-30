import SwiftUI

enum StorageClearTarget: Equatable, Identifiable, Sendable {
    case playbackCache(bytes: Int64)
    case coverCache(bytes: Int64)
    case lyricsCache(bytes: Int64)
    case allCaches(playbackBytes: Int64, coverBytes: Int64, lyricsBytes: Int64)
    case downloadedMusic(bytes: Int64, count: Int, ids: Set<String>)
    case orphanFiles

    var id: String {
        switch self {
        case .playbackCache: return "playbackCache"
        case .coverCache: return "coverCache"
        case .lyricsCache: return "lyricsCache"
        case .allCaches: return "allCaches"
        case .downloadedMusic: return "downloadedMusic"
        case .orphanFiles: return "orphanFiles"
        }
    }

    var dialogTitle: String {
        switch self {
        case .playbackCache: return "确认清理播放缓存？"
        case .coverCache: return "确认清理封面缓存？"
        case .lyricsCache: return "确认清理歌词缓存？"
        case .allCaches: return "确认清理全部缓存？"
        case .downloadedMusic: return "确认清理全部已下载音乐？"
        case .orphanFiles: return "确认清理孤立文件？"
        }
    }

    var confirmButtonTitle: String {
        switch self {
        case .playbackCache: return "清理播放缓存"
        case .coverCache: return "清理封面缓存"
        case .lyricsCache: return "清理歌词缓存"
        case .allCaches: return "清理全部缓存"
        case .downloadedMusic: return "删除全部已下载音乐"
        case .orphanFiles: return "清理孤立文件"
        }
    }

    var isDestructive: Bool {
        switch self {
        case .orphanFiles: return false
        default: return true
        }
    }

    var totalBytes: Int64? {
        switch self {
        case .playbackCache(let bytes): return max(0, bytes)
        case .coverCache(let bytes): return max(0, bytes)
        case .lyricsCache(let bytes): return max(0, bytes)
        case .allCaches(let p, let c, let l): return max(0, p) + max(0, c) + max(0, l)
        case .downloadedMusic(let bytes, _, _): return max(0, bytes)
        case .orphanFiles: return nil
        }
    }

    var confirmationMessage: String {
        switch self {
        case .playbackCache(let bytes):
            return "将清理在线播放缓存（约 \(Self.formatBytes(bytes))），清理后再次播放需重新加载。"
        case .coverCache(let bytes):
            return "将清理本地封面图片缓存（约 \(Self.formatBytes(bytes))），后续会自动重新拉取。"
        case .lyricsCache(let bytes):
            return "将清理本地歌词缓存（约 \(Self.formatBytes(bytes))），不影响手动编辑的自定义歌词。"
        case .allCaches(let p, let c, let l):
            let total = max(0, p) + max(0, c) + max(0, l)
            return "将清理播放缓存（\(Self.formatBytes(p))）、封面缓存（\(Self.formatBytes(c))）与歌词缓存（\(Self.formatBytes(l))），共约 \(Self.formatBytes(total))；不影响已下载和本地导入音乐。"
        case .downloadedMusic(let bytes, let count, _):
            return "将删除全部 \(max(0, count)) 首已下载音乐（约 \(Self.formatBytes(bytes))），删除后无法离线播放。"
        case .orphanFiles:
            return "将扫描并清理播放缓存、下载目录与本地音乐目录中的孤立残留文件。"
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

struct StorageClearConfirmationState: Equatable, Sendable {
    private(set) var pendingTarget: StorageClearTarget?

    var isPresented: Bool { pendingTarget != nil }

    mutating func request(_ target: StorageClearTarget) {
        pendingTarget = target
    }

    mutating func cancel() {
        pendingTarget = nil
    }

    mutating func confirm() -> StorageClearTarget? {
        defer { pendingTarget = nil }
        return pendingTarget
    }
}

enum StorageSettingsFocusSection: String, Hashable, Sendable {
    case prefetchSection
}

@MainActor
struct StorageSettingsView: View {
    let initialFocus: StorageSettingsFocusSection?

    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var localMusic: LocalMusicStore
    @EnvironmentObject private var theme: ThemeManager

    @State private var cacheSize: Int64 = 0
    @State private var coverCacheSize: Int64 = 0
    @State private var lyricsCacheSize: Int64 = 0
    @State private var capBytes: Int64 = CacheSizeCap.current.rawValue
    @State private var message = ""
    @State private var clearConfirmation = StorageClearConfirmationState()
    @State private var didApplyInitialFocus = false
    @AppStorage(CacheBehaviorSettings.streamCacheEnabledKey) private var streamCacheEnabled = true
    @AppStorage(CacheBehaviorSettings.prefetchNextEnabledKey) private var prefetchNextEnabled = true
    @AppStorage(CacheBehaviorSettings.prefetchWifiOnlyKey) private var prefetchWifiOnly = false

    init(initialFocus: StorageSettingsFocusSection? = nil) {
        self.initialFocus = initialFocus
    }

    var body: some View {
        ScrollViewReader { proxy in
            storageForm
                .onAppear {
                    guard !didApplyInitialFocus, let focus = initialFocus else { return }
                    didApplyInitialFocus = true
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(focus, anchor: .center)
                        }
                    }
                }
        }
        .navigationTitle("存储与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            clearConfirmation.pendingTarget?.dialogTitle ?? "",
            isPresented: Binding(
                get: { clearConfirmation.isPresented },
                set: { presented in
                    if !presented { clearConfirmation.cancel() }
                }
            ),
            titleVisibility: .visible,
            presenting: clearConfirmation.pendingTarget
        ) { target in
            Button(target.confirmButtonTitle, role: target.isDestructive ? .destructive : nil) {
                guard let confirmed = clearConfirmation.confirm() else { return }
                Task { await executeClear(confirmed) }
            }
            Button("取消", role: .cancel) {
                clearConfirmation.cancel()
            }
        } message: { target in
            Text(target.confirmationMessage)
        }
        .task { await refresh() }
    }

    private var storageForm: some View {
        Form {
            Section("占用空间") {
                LabeledContent("播放缓存", value: formatBytes(cacheSize))
                LabeledContent("封面缓存", value: formatBytes(coverCacheSize))
                LabeledContent("已下载音乐", value: formatBytes(downloads.totalDownloadedSize))
                LabeledContent("本地导入音乐", value: formatBytes(localMusic.totalSize))
                LabeledContent("歌词缓存", value: formatBytes(lyricsCacheSize))
            }

            prefetchStrategySection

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
                    clearConfirmation.request(.playbackCache(bytes: cacheSize))
                }
                Button("清理封面缓存", role: .destructive) {
                    clearConfirmation.request(.coverCache(bytes: coverCacheSize))
                }
                Button("清理歌词缓存", role: .destructive) {
                    clearConfirmation.request(.lyricsCache(bytes: lyricsCacheSize))
                }
                Button("清理全部缓存", role: .destructive) {
                    clearConfirmation.request(
                        .allCaches(
                            playbackBytes: cacheSize,
                            coverBytes: coverCacheSize,
                            lyricsBytes: lyricsCacheSize
                        )
                    )
                }
                Button("清理全部已下载音乐", role: .destructive) {
                    clearConfirmation.request(
                        .downloadedMusic(
                            bytes: downloads.totalDownloadedSize,
                            count: downloads.downloadedItems.count,
                            ids: Set(downloads.downloadedItems.map(\.id))
                        )
                    )
                }
                Button("清理孤立文件") {
                    clearConfirmation.request(.orphanFiles)
                }
            }

            if !message.isEmpty {
                Section {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var prefetchStrategySection: some View {
        Section {
            Toggle("边播边存", isOn: $streamCacheEnabled)
            Toggle("后台预取下一首", isOn: $prefetchNextEnabled)
                .onChange(of: prefetchNextEnabled) { _, _ in
                    NotificationCenter.default.post(name: CacheBehaviorSettings.settingsChangedNotification, object: nil)
                }
            if prefetchNextEnabled {
                Toggle("仅在 Wi-Fi 下预取下一首", isOn: $prefetchWifiOnly)
                    .onChange(of: prefetchWifiOnly) { _, _ in
                        NotificationCenter.default.post(name: CacheBehaviorSettings.settingsChangedNotification, object: nil)
                    }
            }
        } header: {
            Text("预取与缓存策略")
        } footer: {
            Text("开启「边播边存」后，在线流式播放的音频会自动写入本地缓存，下次同歌优先播放缓存；开启「后台预取下一首」会在播放当前歌曲时提前解析并缓存队列下一首。")
        }
        .id(StorageSettingsFocusSection.prefetchSection)
    }

    private func executeClear(_ target: StorageClearTarget) async {
        switch target {
        case .playbackCache:
            await CacheStore.shared.clearAll()
            await PrefetchedAudioStore.shared.clearAll()
            message = "已清理播放缓存"
        case .coverCache:
            await Task.detached(priority: .utility) { CoverImageCache.shared.clearAll() }.value
            message = "已清理封面缓存"
        case .lyricsCache:
            clearLyricsCache()
            message = "已清理歌词缓存"
        case .allCaches:
            await CacheStore.shared.clearAll()
            await PrefetchedAudioStore.shared.clearAll()
            await Task.detached(priority: .utility) { CoverImageCache.shared.clearAll() }.value
            clearLyricsCache()
            message = "已清理全部缓存"
        case .downloadedMusic(_, _, let ids):
            downloads.clearDownloaded(ids: ids)
            message = "已清理全部已下载音乐"
        case .orphanFiles:
            let c = await CacheStore.shared.sweepOrphans()
            let d = downloads.sweepOrphans()
            let l = localMusic.sweepOrphans()
            let total = c + d + l
            message = total > 0 ? "已清理孤立文件 \(formatBytes(total))" : "未发现孤立文件"
        }
        await refresh()
    }

    private func refresh() async {
        cacheSize = await CacheStore.shared.totalSize()
        coverCacheSize = await Task.detached(priority: .utility) { CoverImageCache.shared.totalSize() }.value
        lyricsCacheSize = await Task.detached(priority: .utility) {
            Self.directorySize(LyricsCache.defaultDirectory) + Self.directorySize(FinalLyricsCache.defaultDirectory)
        }.value
    }

    private func clearLyricsCache() {
        LyricsCache.shared.clearAll()
        FinalLyricsCache.shared.clearAll()
        BiliSubtitleLoader.shared.clear()
    }

    private nonisolated static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return sum + size
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        StorageClearTarget.formatBytes(bytes)
    }
}
