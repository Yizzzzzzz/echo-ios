# Echo for iOS

Echo 的 iOS 版：SwiftUI 原生重写，界面与功能对齐 Android 版，视觉采用 Apple 原生 Liquid Glass。当前版本 **1.0.5**（与 Android 同步发版）。

> 本项目仅供学习与研究。Echo 不提供任何媒体内容；播放内容来自各平台公开接口与用户自行导入的自定义音源，请在平台规则与版权允许的范围内使用。

## 下载

- Gitee Release（与 Android 同一个发布，含 IPA 与校验文件）：https://gitee.com/a269180/echo-public/releases
- IPA 为未签名包，需用 Sideloadly 等工具以自己的 Apple ID 签名安装（免费账号签名有效期 7 天，需定期续签）；也支持通过 BariStore 应用源添加更新源后安装。
- 系统要求：iOS 17.0 及以上。

## 功能（1.0.5）

- **多平台搜索**：酷狗 / 酷我 / 网易云 / 哔哩哔哩 / 咪咕 / QQ音乐 / 喜马拉雅，搜歌曲与歌单，歌手页、每日推荐与 FM。
- **喜马拉雅**：声音 / 专辑 / 主播搜索，专辑与主播页、继续收听、字幕、长音频断点续播、扫码登录与「我的」只读同步；下载与音频缓存关闭。
- **播放竞速**：本平台直链、自定义音源、跨平台候选并行竞速，先返回先播；试听淘汰自动找全曲；GD音乐台兜底（默认开，可关）；每首歌可固定播放源，同一首歌跨源统一身份；播放失败自动一键探活后重试；预加载下一首。
- **自定义音源**：默认音源从 Gitee 仓库 `echo-public/sources` 拉取，恢复默认时动态列目录（新增音源文件夹无需发版即可导入）；冷启动自动一键探活并按延迟排序；导入、启用/停用、多选删除。
- **逐字歌词**：逐字优先（QQ QRC 优先，另含网易云 YRC、酷狗 KRC、AMLL TTML），扫光高亮；本地逐字对齐模型（ExecuTorch，按需下载）；歌词缓存与延迟调整。
- **歌单与库**：我喜欢 / 本地 / 最近播放、收藏歌单、播放全部、批量选择、歌单与播放队列内圆形定位到正在播放；删除等不可逆操作二次确认。
- **平台登录同步**：QQ音乐 / 酷狗 / 网易云 / B站 / 喜马拉雅扫码登录与收藏同步，失败给出明确原因。
- **一起听**：云端房间 + 局域网同步，房主切源同步全员，微调 ±5000ms。
- **外观与统计**：六套平台主题、封面取色（只染强调色）、情绪进度条与高潮点、听歌统计、DLNA 投送（手动 IP 最可靠）、启动引导。

## 从源码构建

需要 macOS 与 Xcode（支持 iOS 26 SDK 的版本可获得完整 Liquid Glass 效果），以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：

```bash
xcodegen generate   # 由 project.yml 生成 Echo.xcodeproj
open Echo.xcodeproj
```

- Bundle ID：`com.kangkang.echo`；部署目标 iOS 17.0。
- 逐字对齐模型不在仓库内，运行时按需下载。
- 仓库内 GitHub Actions 工作流为手动触发，可产出未签名 IPA。

## 相关仓库

- Android 版：https://github.com/Yizzzzzzz/bili-music-player/tree/echo-neriplayer
- 发布与默认音源：https://gitee.com/a269180/echo-public

## 许可证

GPL-3.0，见 [LICENSE](LICENSE)。Echo Android 版基于开源项目 [NeriPlayer](https://github.com/cwuom/NeriPlayer)（GPL-3.0）二次开发，iOS 版为原生重写并保持功能对齐；感谢原作者。
