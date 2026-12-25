import SwiftUI

struct SettingsEntrySpec: Identifiable {
    static let autoSkipKeywords = ["自动跳过", "播放时自动跳过不喜欢", "播放失败时自动跳过"]
    static let playerPage = SettingsEntrySpec(
        "播放页", icon: "play.square",
        keywords: ["常亮", "工具栏", "按钮大小"] + autoSkipKeywords
    )

    let id: String
    let title: String
    let icon: String
    let keywords: [String]

    init(_ title: String, icon: String, keywords: [String] = []) {
        self.id = title
        self.title = title
        self.icon = icon
        self.keywords = keywords
    }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(trimmed) { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

private struct SettingsSectionSpec: Identifiable {
    let id: String
    let title: String?
    let items: [SettingsEntrySpec]

    init(id: String, title: String? = nil, items: [SettingsEntrySpec]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

@MainActor
struct SettingsView: View {
    /// 每次从「我的」重新打开设置 sheet 时刷新 token，用于回顶与清空搜索；
    /// 从子页返回设置根页时 token 不变，保留当前滚动位置。
    var presentationToken: UUID = UUID()

    @EnvironmentObject private var theme: ThemeManager
    @AppStorage(CrashAndSafeModeManager.developerModeKey) private var developerMode = false
    @State private var query = ""
    @State private var lastScrolledToken: UUID?

    private var sections: [SettingsSectionSpec] {
        var list: [SettingsSectionSpec] = [
            SettingsSectionSpec(id: "accounts", items: [
                SettingsEntrySpec("第三方平台登录", icon: "person.crop.circle", keywords: ["账号", "网易云", "QQ", "酷狗", "B站", "登录", "Cookie"]),
                SettingsEntrySpec("自定义音源", icon: "waveform", keywords: ["脚本", "LX", "音源", "GD"])
            ]),
            SettingsSectionSpec(id: "general", items: [
                SettingsEntrySpec("通用", icon: "gearshape", keywords: ["搜索历史", "快捷入口", "开发模式", "安全模式", "密度", "紧凑", "舒适", "触觉", "震动", "反馈"])
            ]),
            SettingsSectionSpec(id: "playback", title: "播放", items: [
                SettingsEntrySpec("音质设置", icon: "hifispeaker", keywords: ["无损", "FLAC", "320k", "128k", "试听", "下载音质"]),
                SettingsEntrySpec("倍速设置", icon: "gauge.with.dots.needle.67percent", keywords: ["倍速", "播放速度"]),
                .playerPage,
                SettingsEntrySpec("歌词", icon: "text.quote", keywords: ["逐字", "翻译", "字号", "歌词"])
            ]),
            SettingsSectionSpec(id: "appearance", items: [
                SettingsEntrySpec("主题设置", icon: "paintpalette", keywords: ["外观", "深色", "浅色", "种子色", "颜色", "封面取色", "配色"]),
                SettingsEntrySpec("背景", icon: "photo", keywords: ["壁纸", "背景图", "模糊", "封面背景", "动态背景"]),
                SettingsEntrySpec("首页与启动", icon: "house", keywords: ["启动页", "首页分组", "引导"])
            ]),
            SettingsSectionSpec(id: "storage", items: [
                SettingsEntrySpec("下载管理", icon: "arrow.down.to.line", keywords: ["下载", "队列", "命名模板"]),
                SettingsEntrySpec("存储与缓存", icon: "internaldrive", keywords: ["缓存", "清理", "LRU", "空间"])
            ]),
            SettingsSectionSpec(id: "sync", items: [
                SettingsEntrySpec("备份与恢复", icon: "arrow.triangle.2.circlepath", keywords: ["同步", "GitHub", "WebDAV", "加密", "密码", "echo-config", "封面映射"]),
                SettingsEntrySpec("一起听", icon: "cloud", keywords: ["房间", "邀请", "同步播放"])
            ]),
            SettingsSectionSpec(id: "update", items: [
                SettingsEntrySpec("软件更新", icon: "arrow.down.circle", keywords: ["版本", "更新日志", "检查更新"])
            ])
        ]

        if developerMode {
            list.append(SettingsSectionSpec(id: "developer", items: [
                SettingsEntrySpec("应用日志", icon: "doc.text.magnifyingglass", keywords: ["日志", "Logger", "诊断"]),
                SettingsEntrySpec("崩溃记录", icon: "exclamationmark.octagon", keywords: ["崩溃", "Crash", "异常"]),
                SettingsEntrySpec("安全模式", icon: "shield.lefthalf.filled", keywords: ["安全模式", "故障", "重置", "诊断包"])
            ]))
        }
        return list
    }

    var body: some View {
        let filteredSections = sections.compactMap { section -> (SettingsSectionSpec, [SettingsEntrySpec])? in
            let visible = section.items.filter { $0.matches(query) }
            return visible.isEmpty ? nil : (section, visible)
        }
        let topAnchorId = sections.first?.items.first?.id
        ScrollViewReader { proxy in
            List {
                if filteredSections.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(filteredSections, id: \.0.id) { section, visible in
                        if let title = section.title {
                            Section(title) {
                                ForEach(visible) { item in
                                    entry(item)
                                        .id(item.id)
                                }
                            }
                        } else {
                            Section {
                                ForEach(visible) { item in
                                    entry(item)
                                        .id(item.id)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索设置或关键词")
            .onAppear {
                resetToTopIfNewPresentation(proxy: proxy, topAnchorId: topAnchorId)
            }
            .onChange(of: presentationToken) { _, _ in
                resetToTopIfNewPresentation(proxy: proxy, topAnchorId: topAnchorId)
            }
        }
    }

    private func resetToTopIfNewPresentation(proxy: ScrollViewProxy, topAnchorId: String?) {
        guard lastScrolledToken != presentationToken else { return }
        lastScrolledToken = presentationToken
        query = ""
        guard let topAnchorId else { return }
        scrollToTopWithoutAnimation(proxy: proxy, id: topAnchorId)
        DispatchQueue.main.async {
            scrollToTopWithoutAnimation(proxy: proxy, id: topAnchorId)
        }
    }

    private func scrollToTopWithoutAnimation(proxy: ScrollViewProxy, id: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(id, anchor: .top)
        }
    }

    @ViewBuilder
    private func entry(_ item: SettingsEntrySpec) -> some View {
        let label = Label(item.title, systemImage: item.icon)
        switch item.title {
        case "自定义音源":
            NavigationLink { AudioSourcesView() } label: { label }
        case "通用":
            NavigationLink { GeneralSettingsView() } label: { label }
        case "音质设置":
            NavigationLink { QualitySettingsView() } label: { label }
        case "倍速设置":
            NavigationLink { PlaybackRateSettingsView() } label: { label }
        case "主题设置":
            NavigationLink { ThemeSettings() } label: { label }
        case "播放页":
            NavigationLink { PlayerPageSettingsView() } label: {
                let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !term.isEmpty && SettingsEntrySpec.autoSkipKeywords.contains(where: { $0.localizedCaseInsensitiveContains(term) }) {
                    Label("播放页 · 自动跳过", systemImage: item.icon)
                } else {
                    label
                }
            }
        case "背景":
            NavigationLink { BackgroundSettingsView() } label: { label }
        case "首页与启动":
            NavigationLink { HomeAndStartupSettingsView() } label: { label }
        case "歌词":
            NavigationLink { LyricsSettingsView() } label: { label }
        case "下载管理":
            NavigationLink { DownloadsView() } label: { label }
        case "存储与缓存":
            NavigationLink { StorageSettingsView() } label: { label }
        case "备份与恢复":
            NavigationLink { CloudSyncView() } label: { label }
        case "第三方平台登录":
            NavigationLink { PlatformAccountsView() } label: { label }
        case "一起听":
            NavigationLink { ListenTogetherView() } label: { label }
        case "软件更新":
            NavigationLink { UpdateSettingsView() } label: { label }
        case "应用日志":
            NavigationLink { LogsListView() } label: { label }
        case "崩溃记录":
            NavigationLink { CrashListView() } label: { label }
        case "安全模式":
            NavigationLink { SafeModeView() } label: { label }
        default:
            EmptyView()
        }
    }
}

@MainActor
private struct PlaybackRateSettingsView: View {
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        List {
            Section {
                Picker("播放倍速", selection: $player.playbackRate) {
                    ForEach(AudioPlayerManager.supportedPlaybackRates, id: \.self) { rate in
                        Text(Self.formatRate(rate)).tag(rate)
                    }
                }
                .pickerStyle(.inline)
            } header: {
                Text("原生倍速")
            } footer: {
                Text("使用系统原生播放器调节播放速度，切换歌曲或重新播放后保持当前倍速。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("倍速设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func formatRate(_ rate: Float) -> String {
        if rate == 1.0 { return "1.0x（正常）" }
        if rate == 0.5 || rate == 1.5 || rate == 2.0 {
            return String(format: "%.1fx", rate)
        }
        return String(format: "%.2fx", rate)
    }
}

@MainActor
private struct GeneralSettingsView: View {
    @AppStorage(EchoAppStorageKeys.recordSearchHistory) private var recordSearchHistory = true
    @AppStorage(EchoAppStorageKeys.listDensity) private var listDensityRaw = EchoListDensity.comfortable.rawValue
    @AppStorage(EchoAppStorageKeys.hapticsEnabled) private var hapticsEnabled = true
    @AppStorage(CrashAndSafeModeManager.developerModeKey) private var developerMode = false

    var body: some View {
        List {
            Section {
                Picker("列表密度", selection: $listDensityRaw) {
                    ForEach(EchoListDensity.allCases) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("触觉反馈", isOn: $hapticsEnabled)
            } header: {
                Text("界面与交互")
            } footer: {
                Text("列表密度影响歌曲行高与间距；开启触觉反馈后，播放、暂停、切歌与收藏等关键操作将触发轻触震动。")
            }
            Section("搜索") {
                Toggle("记录搜索历史", isOn: $recordSearchHistory)
            }
            Section("我的页面") {
                NavigationLink("分类标签顺序") {
                    MineCategoryOrderSettingsView()
                }
            }
            Section {
                Toggle("开发与诊断模式", isOn: $developerMode)
                NavigationLink("手动进入安全模式") {
                    SafeModeView()
                }
            } header: {
                Text("高级与故障排查")
            } footer: {
                Text("开启开发模式后，设置首页将显示「应用日志」「崩溃记录」与「安全模式」入口。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("通用")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct HomeAndStartupSettingsView: View {
    @AppStorage(EchoStartTab.storageKey) private var startTabRaw = EchoStartTab.discover.rawValue
    @AppStorage(EchoAppStorageKeys.hideHomeTab) private var hideHomeTab = false
    @State private var showOnboarding = false

    var body: some View {
        List {
            Section {
                Picker("启动默认页", selection: $startTabRaw) {
                    ForEach(EchoStartTab.allCases) { tab in
                        Text(tab.displayName).tag(tab.rawValue)
                    }
                }
                Toggle("隐藏首页标签", isOn: $hideHomeTab)
            } header: {
                Text("启动")
            } footer: {
                Text("选择「上次离开页」时，每次切换底部标签都会自动记忆。开启「隐藏首页标签」后，底部导航仅显示「搜索」与「我的」。")
            }

            Section("首页内容") {
                NavigationLink {
                    HomeSectionsSettingsView()
                } label: {
                    Label("首页分组", systemImage: "list.bullet.indent")
                }
            }

            Section("引导") {
                Button {
                    showOnboarding = true
                } label: {
                    Label("重看启动引导", systemImage: "hand.wave")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("首页与启动")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView {
                showOnboarding = false
            }
        }
    }
}

@MainActor
private struct HomeSectionsSettingsView: View {
    @AppStorage(EchoAppStorageKeys.homeSections) private var sectionsJSON = ""
    @State private var sections: [HomeSectionConfig] = []

    var body: some View {
        List {
            Section {
                ForEach($sections) { $item in
                    Toggle(item.title, isOn: $item.isVisible)
                }
                .onMove { offsets, destination in
                    sections.move(fromOffsets: offsets, toOffset: destination)
                    persist()
                }
            } header: {
                Text("显隐与排序")
            } footer: {
                Text("点击右上角「编辑」可拖动调整首页分组顺序。")
            }

            Section {
                Button("恢复默认顺序与显隐") {
                    sections = HomeSectionConfig.defaultSections
                    persist()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("首页分组")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
        }
        .onAppear {
            sections = HomeSectionConfig.decode(from: sectionsJSON)
        }
        .onChange(of: sections) { _, _ in
            persist()
        }
    }

    private func persist() {
        sectionsJSON = HomeSectionConfig.encode(sections)
    }
}

@MainActor
private struct MineCategoryOrderSettingsView: View {
    @AppStorage(EchoAppStorageKeys.mineCategoryOrder) private var orderRaw = ""
    @State private var items: [String] = []

    var body: some View {
        List {
            Section {
                ForEach(items, id: \.self) { item in
                    Text(item)
                }
                .onMove { offsets, destination in
                    items.move(fromOffsets: offsets, toOffset: destination)
                    orderRaw = MineCategoryOrder.encode(items)
                }
            } header: {
                Text("拖动调整顺序")
            } footer: {
                Text("点击右上角「编辑」可拖动调整「我的」页面分类标签顺序。")
            }

            Section {
                Button("恢复默认顺序") {
                    items = MineCategoryOrder.defaultOrder
                    orderRaw = MineCategoryOrder.encode(items)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("分类标签顺序")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
        }
        .onAppear {
            items = MineCategoryOrder.decode(from: orderRaw)
        }
    }
}

enum ThemePresetSelection {
    static func isPlatformThemeSelected(
        _ theme: EchoTheme,
        current: EchoTheme,
        useCustomSeedColor: Bool,
        coverColorEnabled: Bool
    ) -> Bool {
        !coverColorEnabled && !useCustomSeedColor && current == theme
    }

    static func isSeedPresetSelected(
        _ hex: String,
        seedColorHex: String,
        useCustomSeedColor: Bool,
        coverColorEnabled: Bool
    ) -> Bool {
        !coverColorEnabled
            && useCustomSeedColor
            && seedColorHex.caseInsensitiveCompare(hex) == .orderedSame
    }

    @MainActor
    static func selectPlatformTheme(
        _ item: EchoTheme,
        theme: ThemeManager,
        coverColor: CoverColorStore
    ) {
        theme.current = item
        theme.useCustomSeedColor = false
        coverColor.isEnabled = false
        theme.coverPalette = nil
    }

    @MainActor
    static func selectSeedColor(
        hex: String,
        theme: ThemeManager,
        coverColor: CoverColorStore
    ) {
        theme.seedColorHex = hex
        theme.useCustomSeedColor = true
        coverColor.isEnabled = false
        theme.coverPalette = nil
    }
}

@MainActor
private struct ThemeSettings: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverColor = CoverColorStore.shared

    private var customColorBinding: Binding<Color> {
        Binding(
            get: { ThemeColorHelper.color(fromHex: theme.seedColorHex) ?? theme.current.accentColor },
            set: { newColor in
                ThemePresetSelection.selectSeedColor(
                    hex: ThemeColorHelper.hexString(from: newColor),
                    theme: theme,
                    coverColor: coverColor
                )
            }
        )
    }

    var body: some View {
        List {
            Section("外观模式") {
                Picker("深浅色外观", selection: $theme.colorSchemePreference) {
                    ForEach(EchoColorSchemePreference.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("使用自定义种子色", isOn: $theme.useCustomSeedColor)
                if theme.useCustomSeedColor {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(ThemeManager.seedPresets, id: \.hex) { preset in
                                let selected = ThemePresetSelection.isSeedPresetSelected(
                                    preset.hex,
                                    seedColorHex: theme.seedColorHex,
                                    useCustomSeedColor: theme.useCustomSeedColor,
                                    coverColorEnabled: coverColor.isEnabled
                                )
                                Button {
                                    ThemePresetSelection.selectSeedColor(
                                        hex: preset.hex,
                                        theme: theme,
                                        coverColor: coverColor
                                    )
                                } label: {
                                    VStack(spacing: 4) {
                                        Circle()
                                            .fill(ThemeColorHelper.color(fromHex: preset.hex) ?? .accentColor)
                                            .frame(width: 28, height: 28)
                                            .overlay {
                                                if selected {
                                                    Image(systemName: "checkmark")
                                                        .font(.caption2.weight(.bold))
                                                        .foregroundStyle(.white)
                                                }
                                            }
                                        Text(preset.name)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    ColorPicker("自定义种子色", selection: customColorBinding, supportsOpacity: false)
                }
            } header: {
                Text("种子色")
            } footer: {
                Text("开启后仅改变强调色与选中态，不改变页面背景；关闭时恢复使用下方平台主题预设。")
            }

            Section {
                ForEach(EchoTheme.allCases) { item in
                    Button {
                        ThemePresetSelection.selectPlatformTheme(
                            item,
                            theme: theme,
                            coverColor: coverColor
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Circle().fill(item.accentColor).frame(width: 24, height: 24)
                            Text(item.displayName).foregroundStyle(.primary)
                            Spacer()
                            if ThemePresetSelection.isPlatformThemeSelected(
                                item,
                                current: theme.current,
                                useCustomSeedColor: theme.useCustomSeedColor,
                                coverColorEnabled: coverColor.isEnabled
                            ) {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("平台主题预设")
            } footer: {
                Text("仅改变强调色与选中态，不改变页面背景。")
            }

            Section {
                Toggle("跟随歌曲封面颜色", isOn: $coverColor.isEnabled)
                if coverColor.isEnabled, let palette = coverColor.palette {
                    HStack(spacing: 12) {
                        Text("当前封面取色")
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 8) {
                            Circle()
                                .fill(palette.primary)
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                            Circle()
                                .fill(palette.secondary)
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        }
                    }
                }
            } header: {
                Text("封面取色")
            } footer: {
                Text("开启后仅随当前歌曲封面主色改变强调色与选中态，不改变页面背景；关闭或无封面时回退至上方主题设置。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("主题设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
