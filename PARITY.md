# Echo iOS 与 Android 0.4.18 页面规格

基线为 echo-neriplayer `e7b419b83`（0.4.18），以下 Kotlin 路径相对 `app/src/main/java/moe/ouom/neriplayer/ui/`。中文取自 `app/src/main/res/values/strings_navigation.xml`、同目录其他 strings 文件和 `modules/common/src/main/res/values/strings_*.xml`。以下描述手机竖屏默认布局，实施差距另列。

## 导航和页面

* `NeriAppNavigationPresentation.kt`、`NeriAppPreferences.kt`、`component/navigation/NeriBottomBar.kt`、`navigation/AppNavigationScaffold.kt` → App.swift。默认三项，首页 Home、搜索 Search、我的 LibraryMusic。无可见首页模块时安卓可隐藏首页，调试仅开发模式。Material 栏高 72，图标在文字上方，线框切圆角实心，选中图标背后 64×32 secondaryContainer 胶囊（默认透明度 0.72），onSecondaryContainer 色和半粗文字，未选 onSurfaceVariant。设置从我的进入。
* `screen/tab/home/{HomeScreen,HomeSectionHeader,HomeMajorSectionBlocks,HomeContinueSection,BiliMusicHomeSections}.kt` → DiscoverView。发现内容对应「首页」。分时问候、日期星期、刷新，按使用记录横排继续播放，随后雷达（私人雷达、雷达歌单、每日推荐、私人 FM）、趋势歌曲（热力飙升、推荐新歌、热歌榜、新歌榜）、推荐歌单（为你推荐、每日推荐歌单、精品、热门、ACG）、Bilibili 音乐榜及音乐热门，按数据及配置显示。顺序见 `modules/model/src/main/java/moe/ouom/neriplayer/data/model/settings/home/HomeSectionOrder.kt`。
* `screen/tab/library/{LibraryV4Header,LibraryV4State,LibraryScreen,LibraryScreenRemotePlaylistContent}.kt` → MineView。空标题，右上柱状图「播放统计」再齿轮「设置」。渐变卡 48 圆头像、昵称、统计或「我的音乐库 / 登录平台账号以同步歌单」、右箭头。四等分心形我喜欢、下载、文件夹本地、均衡器音源。最近播放非空时显示全部和横向 104 方封面、歌曲、歌手。筛选选中用 primaryContainer 和 onPrimaryContainer，未选用 surfaceContainerLow 和 onSurfaceVariant。横滑筛选本地、收藏、QQ音乐、网易云、哔哩哔哩、酷狗、音乐服务器，网易云专辑归入网易云。
* `screen/tab/explore/{ExploreScreen,ExploreLxSearchSupport,ExploreSearchResultRows}.kt` → SearchView、SongRowView。搜索标题，固定单行玻璃胶囊「搜索关键词」，左搜索、右清空，间距 10 后平台条（高 40、左右内距 18、间隔 8，选中 secondaryContainer、未选 surfaceContainerHigh）、搜索历史（最多 15 项，可删除或清空）、结果类型和列表。默认酷狗，后接酷我、网易云、哔哩哔哩、咪咕。此提交的 exploreSearchSourceDisplayOrder 后续为网易云账号、链接识别，iOS 按任务指定第六项 QQ音乐。结果行水平 16、垂直 12，48 方圆角 10 封面、标题、歌手 · 专辑、时长、竖三点。
* `component/playback/NeriMiniPlayer.kt` → MiniPlayerBar。导航上方 56 高，水平 12，封面 40，歌名歌手两行，宽度允许时前后切歌，中间播放暂停，按钮 48，横滑切歌，上滑或点开完整播放。
* `screen/nowplaying/{NowPlayingScreen,NowPlayingTrackIdentity,NowPlayingQueueSheet,NowPlayingPageSwipe}.kt`、`screen/nowplaying/cover/NowPlayingCoverActionToolbar.kt` → FullPlayerView。下箭头、收藏、评论、更多，大封面、曲目信息、歌词预览、进度时间、播放模式 / 上一首 / 播放暂停 / 下一首 / 队列，辅助栏定时、音量、添加到歌单。队列底部弹层。
* `screen/lyrics/LyricsScreen.kt`、`screen/nowplaying/lyrics/` → FullPlayerView 歌词。顶部返回、歌名歌手、收藏、更多，滚动歌词居中跟随、点行定位，空态「暂无歌词」，译音入口、进度和播放控制。逐字功能沿用设置「优先使用逐词歌词」。
* `screen/tab/settings/{SettingsScreen,page/SettingsPage}.kt` → SettingsView。搜索设置，下按 SettingsHomePageGroups 分卡：第三方平台登录与自定义音源；通用与语言；播放、音质、音效；主题、播放页、背景、首页与启动、动效；歌词与外部歌词；下载、存储、网络、流量；备份与一起听；软件更新。登录、下载、一起听参考 `screen/tab/settings/auth/`、`screen/download/DownloadManagerScreen.kt`、`screen/tab/settings/listentogether/`，未接入的操作禁用并用 common_coming_soon「敬请期待」。
* `screen/tab/settings/sources/SettingsCustomSourcesSection.kt` → AudioSourcesView。已启用 / 总数、粘贴脚本、链接导入、批量导入链接、一键探活、GD音乐台兜底源 · 内置、脚本列表（开关、排序、置顶、删除）。解析策略保留 iOS Core 下列规则。
* `theme/PlatformTheme.kt` → ThemeManager。按浅 / 深色读取 primary、背景、文字、容器和头部渐变。primary 依次为 QQ绿 146B41 / 31C27C，网易云红 AE1B18 / FF6B63，酷狗蓝 0760B0 / 5CB8FF，B站粉 A62452 / FF8AB0，深邃黑 1A1C1E / E8EAED，紫藤 6842B5 / C7B0FF。

## 进度条

安卓 0.4.18 起：高潮鼓起段未播放也显情绪色（全强度 alpha，待真机目测），非高潮未播段保持原轨道色，覆盖手机/车机/歌词/平板迷你播放器全部表面；分析管线移植上游全音频分析，高潮段为实测起止与峰值（ChorusSpan，首项主高潮），整曲情绪为 top-3 占比重归一化并带 BPM，entry/apex/exit 按占比顺序着色；旧缓存无实测段/占比时回退 starts±halfSpan 与分段探针。已知差距：分析上限 600 秒（上游 900 秒）、占比为 top-3 重归一化、歌词情绪词库有界、统计未与占比融合。iOS 本轮仍不做情绪条，未播段保持默认轨道原色，仅已播段低饱和渐变，无浮点；以上仅记录待移植。

## 玻璃效果
- **Default ON** when the device supports it (`iOS 26+` uses native `GlassEffectContainer` / `.glassEffect`; `iOS 17–25` uses `.ultraThinMaterial` blur fallback).
- **No manual toggle (151 excluded)**: 设置页不提供「液态玻璃」手动开关，`LiquidGlass.swift` 不再读取 `echo.liquidGlass.enabled` 存储值，支持时默认开启，仅尊重系统「降低透明度」（Reduce Transparency，开启时回退 `secondarySystemBackground`）。

## Core Audio Resolution & Engine Parity
- **Race rules (`Resolver.swift`)**:
  - Bilibili uses direct resolution only.
  - Other platforms try direct resolution first, then race cross-platform search + direct + LX scripts (max 4 concurrent script slots, 1 slot reserved for cross-platform while searching, fairness burst cap of 3).
  - GD Music fallback starts after 3s elapsed OR when all primary tasks exhaust; first valid non-preview URL wins even after GD starts; 25s overall timeout.
- **GD strict match (`GdMusic.swift`)**:
  - NFKC + lowercased + punctuation-stripped title match, exact sorted artist set match, version/recording marker subset check (`live`, `cover`, `remix`, `dj`, `伴奏`, `翻唱`, etc.).
- **LX JavaScriptCore host (`LxScriptEngine.swift`)**:
  - Supports `lx.on`, `lx.send`, `lx.request`, `setTimeout`/`setInterval`, `lx.utils.buffer`, `lx.utils.crypto` (`md5`, `sha1`, `sha256`, `sha384`, `sha512`, `aesEncrypt` ECB/CBC).
  - Known gaps vs Android: `rsaEncrypt` and `zlib` (`inflate`/`deflate`) throw unsupported; Netease direct resolution uses public endpoint (no authenticated EAPI v1 session yet).

## 首页数据与核验边界

* `viewmodel/tab/NeteaseHomeRecommendations.kt`、`viewmodel/tab/bili/BiliMusicHomeRepository.kt` 和 `modules/platform/src/main/java/moe/ouom/neriplayer/platform/bilibili/api/client/{BiliClient,BiliVideoIdCodec}.kt` → HomeFeed.swift。榜单按发布时间和 ID 取最新一期，优先完整官方 MV 身份，再取有效投稿。无身份的条目过滤。iOS 用公开接口和已有 SearchClient 适配歌曲，未接入安卓账号及缓存层，未在线验证榜单、歌单和可播放性。
* 首页「继续播放」暂用本机最近歌曲，安卓依据歌单等使用记录。登录后推荐、官方 MV 身份补查、首页排序与隐藏、平板侧栏和拖动重排未移植。统计从本版首次实际播放开始按曲目计数，不推算旧数据、时长和分时排行。
* 搜索当前只接歌曲。歌单、视频、创作者分类仅显示；QQ 第六项为任务指定。账号登录同步、下载、逐词、译音、一起听保留未启用入口。设置中仅已接入项可用。音源支持手动导入、前后移动和置顶，尚无默认源自动导入、探活、拖动和详情校验。评论、定时器未启用。
* 保留 `LiquidGlass.swift` 的编译器和系统版本双重保护、默认开关与降低透明度处理。手机布局以源码为依据，图标、字号、动效及系统弹层仍需设备截图核对。Swift 5 模式语法检查与 Linux 离线样例无法覆盖 SwiftUI 类型检查、JavaScriptCore、AVFoundation、锁屏及真机显示。


## 块 1-4 实施完成情况与未联调 / 降级清单

### 块 1-3 已落地模块（汇总）
- **导航与首页/我的**：启动默认页（含上次离开页）、首页分组显隐与排序、启动引导、我的页昵称与置顶快捷入口、App Shortcuts / Deep Link 路由。
- **播放与歌词**：完整播放页（横屏双栏、工具栏位置、控制大小、屏幕常亮）、歌词页、歌词编辑与分享卡片、睡眠定时、音质策略、原生倍速（061）与播放缓存（LRU + 孤儿文件清理）。
- **下载、本地与同步**：下载队列与命名模板、本地音乐导入、第三方平台账号凭据管理、远端歌单镜像、GitHub / WebDAV 云同步、一起听入口页（功能待后续实现）。

### 块 4 已落地模块
- **133 统计看板 / 排行 / 日历热力**：新增 `PlayEventStore`（落盘 `play_events.json`，上限 5000 条）与 `PlayStatsAggregator`，`PlayStatsView` 接入我的页右上柱状图入口，提供总览、听歌洞察、Swift Charts 24h 节律、近 12 周日历热力与歌曲/歌手 Top 排行（注明详细统计起始日期并兼容合并历史 `playCounts`）。
- **162 月度 / 年度报告**：`ListeningReportView` 基于事件生成本月/年度报告，数据不足（< 3 次）如实提示，支持 `ImageRenderer` + `ShareLink` 分享报告图片卡。
- **140 设置配置密码保护**：`ConfigExportCrypto` 使用 `CryptoKit` AES-GCM + HKDF-SHA256 实现 `.echo-config` 加密导出与密码解密导入，默认排除凭据，勾选包含凭据时显式警告。
- **146 设置分组搜索与语言项**：`SettingsView` 支持标题 + 别名关键词搜索，补齐块 1-4 新页入口；新增「语言与内容」选项存储（跟随系统 / 简体中文），如实注明当前仅完成简体中文文案。
- **147 主题种子色**：`ThemeManager` 扩展外观模式（跟随系统/浅色/深色 `preferredColorScheme`）与自定义种子色（预设色板 + `ColorPicker`），保留全部平台主题。
- **149 背景图模糊**：`BackgroundSettingsStore` + `BackgroundSettingsView` 支持 `PhotosPicker` 选图降采样存 Documents、透明度/模糊半径/明暗滑杆、播放页封面模糊背景开关、动态缩放背景（尊重系统「减弱动态效果」）、恢复默认。
- **155 日志与崩溃列表**：`LogStore`（环形缓冲 1000 条落盘 + `LogSanitizer` 脱敏）、`CrashAndSafeModeManager`（仅保留 `NSSetUncaughtExceptionHandler` 与连续启动失败安全模式，164 原生信号崩溃捕获不做，由系统 `.ips` 负责），开发模式开关开启后显示诊断入口。
- **157 安全模式与故障导出重置**：连续启动失败（>= 3 次）自动进入 `SafeModeView`，支持导出脱敏诊断包、分项重置（通用设置/音频缓存/歌词覆盖/默认主题背景）与正常启动，设置中提供手动入口。
- **158 更新检查与 Markdown 日志**：`SemanticVersion` 纯函数版本比较、`UpdateCheckService`（默认留空不发起请求，用户配置 JSON 源后请求 `{version, notes, url}`）与 `AttributedString(markdown:)` 渲染（失败降级纯文本）。
- **163 同步封面 URL 映射**：`CoverUrlMappingStore` 持久化 `songId -> coverURL`，随 `LibraryArchive` 备份与 `CloudSyncService` 同步包一起导出/合并，同步后优先使用映射封面，备份页可查看数量与清空。

### 未联调 / 降级说明（诚实记录）
1. **无 macOS / Xcode 编译器环境**：所有 Swift / SwiftUI / Charts / CryptoKit / PhotosUI 代码均未在 Xcode 中实际编译运行，也未执行 `xcodebuild test`。
2. **原生崩溃详情受 iOS 限制**：`CrashAndSafeModeManager` 仅保守记录未捕获 `NSException`（164 信号捕获不做），无法替代系统级 Mach/PLCrashReporter 完整符号化堆栈。
3. **更新源未定**：iOS 独立版本发布源尚未确定，默认留空不编造地址，需配置自建 JSON 源后联调。
4. **多语言未完成**：设置中的语言项仅持久化偏好，尚未提供英文或其他语言的 `.strings` / `.xcstrings` 资源。
5. **未真机验证**：所有范围调整、倍速控制与 148 封面取色均未在 macOS / Xcode 编译或真机运行，视觉观感与系统交互效果待真机实测确认。

## 最终范围（2026-12-23 拍板）

按 Antigravity 审核清单执行（59 项不做），并落实两项例外：
- **一起听（107 / 111–118）**：仅保留入口，功能以后实现。`ListenTogetherView` 改为纯说明入口页（不调用 `ListenTogetherManager`）；`App.swift` 不再 `attachPlayer`，107 深度链接唤起仅弹窗提示「一起听功能以后再做」，不触发 `joinRoom`。
- **148 封面取色（已实现）**：新增 `Echo/Core/CoverColorExtractor.swift`（RGBA 量化分桶 + HSB 钳制纯函数提取、`CoverColorStore` 异步下载/32×32 降采样/内存缓存/竞态保护，`echo.coverColor.enabled` 默认开启）；接入 `FullPlayerView`（背景渐变与 `playerAccent` 强调色，关闭或无封面时完全回退平台主题）及 `SettingsView` 主题设置开关与主/次色预览；新增 `Tests/CoverColorTests.swift` 纯函数单测。

### 本次实际移除/调整入口（按编号）
- **031 / 032 Subsonic**：移除 `MineView` 分类「音乐服务器」及对应 Section、移除 `PlatformAccountsView`「音乐服务器」Section。
- **055 一键探活**：移除 `AudioSourcesView` 禁用的「一键探活」按钮及 `SettingsView` 自定义音源搜索关键词「探活」。
- **060–067 音效 PCM 不做 / 061 保留原生倍速**：`SettingsView`「音效与倍速」改为「倍速设置」（0.5x–2.0x 原生倍速 Picker），`AudioPlayerManager` 新增持久化 `playbackRate` 并在播放/恢复/锁屏 Now Playing 同步真实倍速。
- **070 音量滑杆**：移除 `FullPlayerView` 音量按钮、volume sheet、`SystemVolume(MPVolumeView)` 及无用 `import MediaPlayer`。
- **088 / 089 悬浮歌词**：移除 `SettingsView`「悬浮与外部歌词」条目与路由，移除 `App.swift` 的 `FloatingLyricsOverlay()` 挂载。
- **151 液态玻璃开关**：移除 `SettingsView`「高级模糊效果 / 液态玻璃」开关与关键词，`LiquidGlass.swift` 不再读取 `echo.liquidGlass.enabled`，支持时默认开启并仅尊重系统「降低透明度」。
- **153 / 154 + 占位**：移除 `SettingsView`「网络设置」「流量管理」「播放设置」「动效设置」条目及 `default` 的「敬请期待」占位行，全仓 UI 不再出现「敬请期待」。
- **164 原生信号崩溃捕获**：`DiagnosticsStore.swift` 移除 POSIX `signal` handler 注册与 `echoWriteSignalMarker`，保留 `NSSetUncaughtExceptionHandler` 与 155/157 安全模式。
- **其余不做项**：经全仓排查（018 评论、020 备用登录、038/039、046 心动、048、076、086/087、090–095、099–105、109 剪贴板自动读、124 HLS、126 自选下载目录、127、136/138、141、150 音频响应、156 探针、159/160），代码中本无 UI 入口（仅保留手动复制按钮与保留项 149/152/155/157/158）。

### Dormant 代码清单（无 UI 入口、未挂载）
- 悬浮歌词：`Echo/Views/PlayerLyricsSettingsViews.swift`（`FloatingLyricsSettingsView`）、`Echo/Views/Components/PlayerWidgets.swift`（`FloatingLyricsOverlay`）
- Subsonic：`Echo/Views/MusicServerView.swift`、`Echo/Core/SubsonicClient.swift`
- 一起听底层：`Echo/Core/ListenTogetherClient.swift`、`Echo/Core/ListenTogetherModels.swift`、`Echo/Player/ListenTogetherManager.swift`

## 批次 A：网易云 / QQ音乐 / 酷狗 扫码登录与账号同步（2026-12-24）

### 已落地能力
- **共享基础设施 (`Echo/Core/PlatformAccountModels.swift`)**：统一 `PlatformAccountError`、`PlatformProfileStorage`（UserDefaults 存 uid/nickname/avatar，不存凭据）、`RemotePlaylistSummary`、`PlatformPagination.evaluate` 全量分页判定（遵循 QQ 499 数量对齐规则）、Cookie 解析/合并、MD5/AES/RSA 加密工具与禁重定向 `URLSessionTaskDelegate`。
- **网易云音乐 (`Echo/Core/NeteaseAccountClient.swift`)**：weapi 双层 AES-128-CBC + 1024-bit 原始 RSA；unikey 扫码创建/轮询/确认后校验 `MUSIC_U`；`__csrf` 预热、账号资料、用户歌单分页（区分我喜欢/创建/收藏）、歌单详情 `trackIds` + `/weapi/v3/song/detail` 分页、每日推荐歌曲/歌单、私人 FM。
- **QQ 音乐 (`Echo/Core/QqMusicAccountClient.swift`)**：QQ ptqr（`ptqrshow`/`ptqrlogin`/`check_sig` 禁重定向/`oauth2.0/authorize` 禁重定向/`musicu` 换取凭据）+ 微信（`qrconnect`/`lp.open.weixin.qq.com`/`musicu`）双通道；`QqMusicAuthBundle` JSON 存储并兼容手动粘贴 Cookie；资料、创建/收藏歌单列表、`CgiGetDiss` 分页歌曲。
- **酷狗音乐 (`Echo/Core/KugouAccountClient.swift`)**：`KugouGateway` 设备身份与 `/risk/v3/r_register_dev` 注册、`ANDROID`/`WEB`/`REGISTER` 签名与 RSA-PKCS1 信封；H5 二维码生成与轮询；资料补全（`/v3/get_my_info`）、歌单列表分页（区分我喜欢/创建/收藏）、歌单歌曲 `cloudlist v4` + `pubsongs v2` 回退分页。
- **UI 集成**：`PlatformQrLoginView.swift`（三平台通用扫码 sheet，QQ 支持 QQ/微信切换）、`RemotePlatformPlaylistView.swift`（逐页加载/数量对齐/失败续拉/播放全部）、`PlatformAccountsView.swift`（三平台扫码入口、昵称展示、退出/手动粘贴清旧资料）、`MineView.swift`（头像选择器接入三平台真实资料、替换三平台歌单占位）、`DiscoverView.swift` + `AppPreferences.swift`（网易云登录后展示「每日推荐」「私人 FM」）。
- **单测 (`Tests/PlatformAccountTests.swift`)**：覆盖 QQ 499 分页判定、QQ `hash33`/`ptuiCB`/`wx_errcode`/`musicu` 向量、酷狗三套签名安卓已知向量、网易 weapi 加密与歌单分类、Cookie 合并、资料存储与旧版 `HomeSectionConfig` 兼容解码。

### 未联调 / 未验证项（诚实记录）
- **未在 macOS / Xcode 编译或运行单测**：本机为 Linux 环境无 `swiftc`/`xcodebuild`，未执行实际编译与 `xcodebuild test`。
- **未真机扫码联调**：网易云 / QQ（QQ & 微信通道）/ 酷狗三平台的真实扫码、服务端风控（如网易云 `ydDeviceToken` 留空、酷狗设备注册风控）、歌单与 499+ 曲目分页拉取均未在真机实测。
- **网易云「专辑」子页**：Mine 网易云分类下的「专辑」子页仍为后续版本占位，本批次聚焦歌单同步。
