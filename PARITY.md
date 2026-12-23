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
- **User control**: Settings toggle (`设置 → 主题设置 → 高级模糊效果 → 液态玻璃`, persisted via `echo.liquidGlass.enabled`) can turn it OFF (falling back to solid `secondarySystemBackground`), and system Reduce Transparency is respected.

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
