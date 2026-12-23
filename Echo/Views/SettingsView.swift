import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @State private var query = ""

    private let groups = [
        ["第三方平台登录", "自定义音源"],
        ["通用", "语言与内容"],
        ["播放设置", "音质设置", "音效与倍速"],
        ["主题设置", "播放页", "背景", "首页与启动", "动效设置"],
        ["歌词", "悬浮与外部歌词"],
        ["下载管理", "存储与缓存", "网络设置", "流量管理"],
        ["备份与恢复", "一起听"],
        ["软件更新"]
    ]
    private let icons = [
        ["person.crop.circle", "waveform"],
        ["gearshape", "globe"],
        ["play.circle", "hifispeaker", "slider.horizontal.3"],
        ["paintpalette", "play.square", "photo", "house", "sparkles"],
        ["text.quote", "rectangle.on.rectangle"],
        ["arrow.down.to.line", "internaldrive", "network", "chart.bar"],
        ["arrow.triangle.2.circlepath", "cloud"],
        ["arrow.down.circle"]
    ]

    var body: some View {
        List {
            ForEach(groups.indices, id: \.self) { section in
                Section {
                    ForEach(groups[section].indices, id: \.self) { index in
                        let title = groups[section][index]
                        if query.isEmpty || title.localizedCaseInsensitiveContains(query) {
                            entry(title, icon: icons[section][index])
                                .listRowBackground(theme.current.palette.surfaceContainerLow)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(theme.current.palette.background)
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索设置")
    }

    @ViewBuilder private func entry(_ title: String, icon: String) -> some View {
        let label = Label(title, systemImage: icon)
        switch title {
        case "自定义音源":
            NavigationLink { AudioSourcesView() } label: { label }
        case "音质设置":
            NavigationLink { QualitySettingsView() } label: { label }
        case "主题设置":
            NavigationLink { ThemeSettings() } label: { label }
        case "下载管理":
            NavigationLink { DownloadsView() } label: { label }
        case "存储与缓存":
            NavigationLink { StorageSettingsView() } label: { label }
        case "备份与恢复":
            NavigationLink { CloudSyncView() } label: { label }
        case "第三方平台登录", "一起听", "歌词":
            NavigationLink { PendingSettings(title: title) } label: { label }
        default:
            HStack {
                label
                Spacer()
                Text("敬请期待").font(.caption)
            }.foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct PendingSettings: View {
    let title: String

    var fromPlayer = false
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        List {
            switch title {
            case "第三方平台登录":
                ForEach(["网易云音乐", "哔哩哔哩", "QQ 音乐", "酷狗音乐"], id: \.self) { platform in
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle").font(.largeTitle)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(platform).font(.headline)
                                Text("登录后可使用平台相关功能").font(.caption)
                                Text("未保存授权").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("登录") {}.buttonStyle(.bordered).disabled(true)
                        }
                    }.listRowBackground(theme.current.palette.surfaceContainerLow)
                }
                Section {
                    LabeledContent("音乐服务器") { Button("管理服务器") {}.disabled(true) }
                }
            case "下载管理":
                Section {
                    Label("下载进度", systemImage: "icloud.and.arrow.down")
                    HStack {
                        Text("已下载歌曲")
                        Spacer()
                        Text("占用空间")
                    }
                    Label("搜索已下载的歌曲…", systemImage: "magnifyingglass")
                } header: { Text("管理音乐下载和本地文件") }
                Section {
                    Text("下载音质")
                    Text("下载目录")
                }
            case "一起听":
                Section {
                    if fromPlayer { Button("创建房间") {}.disabled(true) }
                    Button("加入房间") {}.disabled(true)
                } footer: { Text("粘贴或输入邀请信息后加入房间") }
                Section {
                    Text("一起听服务器")
                    Text("默认昵称")
                    Text("重置唯一身份标识符")
                }
            case "歌词":
                Toggle("优先逐字歌词", isOn: $player.preferWordLyrics)
            default:
                EmptyView()
            }
        }
        .scrollContentBackground(.hidden).background(theme.current.palette.background)
        .safeAreaInset(edge: .top, spacing: 0) {
            if title != "歌词" {
                Text("敬请期待").font(.subheadline).foregroundStyle(theme.current.palette.onSurfaceVariant)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct ThemeSettings: View {
    @EnvironmentObject private var theme: ThemeManager
    @AppStorage(EchoGlassSettings.storageKey) private var glass = EchoGlassSettings.deviceSupportsGlass

    var body: some View {
        List {
            Section("主题预设") {
                ForEach(EchoTheme.allCases) { item in
                    Button { theme.current = item } label: {
                        HStack(spacing: 12) {
                            Circle().fill(item.accentColor).frame(width: 24, height: 24)
                            Text(item.displayName)
                            Spacer()
                            if theme.current == item { Image(systemName: "checkmark") }
                        }
                    }.buttonStyle(.plain)
                }
            }
            Section("高级模糊效果") { Toggle("液态玻璃", isOn: $glass) }
        }.navigationTitle("主题设置").navigationBarTitleDisplayMode(.inline)
    }
}
