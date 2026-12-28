# 喜马拉雅（Ximalaya）平台接入说明（Phase 1 + 2 / Echo iOS 1.0.2）

> 更新时间：2026-12-28（非官方公开接口实现，标有「未真机验证」的项需在真机 / 住宅 IP 下实测确认）

## 1. 接口清单与验证状态表

| 能力 | 接口路径 | 请求头 / 参数 | 状态 | 说明 |
| --- | --- | --- | --- | --- |
| 统一请求签名 | `xm-sign` 头 | `head = 8位hex + 4位hex + base62(nowMs, 左补0到8位) + "0202"`；`plaintext = head + crc32(head)8位小写hex`；`AES-128-CBC(key=iv="y3hbnr8d4s2ztjbc", PKCS7)`；`"&&" + base64url(ct,去填充) + "_2"` | 算法已单测，住宅 IP 待真机验证 | 全站唯一生成器 `XimalayaClient.xmSign(nowMs:randomHex8:randomHex4:)`，Base62 字母表为 `0-9a-zA-Z` |
| 声音 / 专辑搜索 | `GET https://www.ximalaya.com/revision/search?core=track\|album&kw=&page=&rows=&spellchecker=true&condition=relation&device=web` | `xm-sign` + `Referer` + 可选 `Cookie` | 住宅 IP 未真机验证 | `ret=200`，解析 `data.result.response.docs[]`、`numFound`/`currentPage`/`totalPage`；`reason` 含 `risk` 或 `riskLevel > 0` 且无结果抛 `riskControl` |
| 主播搜索 | 同上，依次尝试 `core=anchor` → `core=user` → 专辑搜索派生去重 | `xm-sign` + `Referer` + 可选 `Cookie` | `core` 值与返回形状未真机验证 | 前两路均失败或为空时由专辑结果按主播 uid/昵称派生去重，UI 与模型显式标记 `isDerivedFallback`，不假装接口成功 |
| 专辑详情 | `GET https://www.ximalaya.com/revision/album/v1/simple?albumId=` | `xm-sign` + 专辑页 `Referer` + 可选 `Cookie` | 未真机验证 | 解析 `data.albumPageMainInfo`，容错补齐 `anchorUid`（含从 `anchorUrl` 提取）与 `trackCount` |
| 专辑曲目（主） | `GET https://mobile.ximalaya.com/mobile/v1/album/track/?albumId=&pageSize=&pageId=` | 专辑页 `Referer` + 可选 `Cookie` | 未真机验证 | `ret=0`，解析 `data.list[]`、`maxPageId`/`totalCount`/`pageId`，含 `isPaid`/`isFree`/`isAuthorized`/`orderNo` |
| 专辑曲目（备/倒序主） | `GET https://www.ximalaya.com/revision/play/v1/show?id=<albumId>&num=<page>&sort=<0正序/1倒序>&size=&ptype=0` | `xm-sign` + 专辑页 `Referer` + 可选 `Cookie` | 已验证（`ptype=1`）；`ptype=0` 分页待真机验证 | 正序时主路空/失败级联，倒序时先走本路 `sort=1`（mobile 路倒序参数未证实）；未返回付费标记时 `isPaid=false` 且 `raw["paidStatus"]="unknown"`，不断言免费 |
| 声音详情与文稿 | `GET https://www.ximalaya.com/revision/track/simple?trackId=` | `xm-sign` + 声音页 `Referer` + 可选 `Cookie` | 已验证（免登录） | 解析 `anchorName`/`isAuthorized`/`userPermission`/`albumHasBuy`/`isVipFree`；文稿优先 `draft` 次选 `richIntro`（HTML 清洗） |
| 音频直链（主） | `GET https://www.ximalaya.com/mobile-playpage/track/v3/baseInfo/<nowMs>?device=www2&trackQualityLevel=2&trackId=` | `UA=ting_6.7.9(GM1900,Android29)` + 声音页 `Referer` + `xm-sign` + 可选 `Cookie` | 未真机验证 | `ret`: 0 正常 / 50 未登录 / 1001 繁忙 / -3 不存在；按 `M4A_128 > MP3_64 > MP3_32 > 其它` 排序，经 `decryptUrl` 本地解密；`isAuthorized=false` 或无可用链抛权益错误 |
| 音频直链（备/免费） | `GET https://m.ximalaya.com/tracks/<id>.json` | m 站声音页 `Referer` + 可选 `Cookie` | 未真机验证 | 明文 `play_path_64 > play_path_32 > play_path`，主路失败（含付费专辑免费集在主路被拒）时级联；本路同样过权益门，付费无权益的链不接受 |
| 音频直链（第三路） | `GET https://mobile.ximalaya.com/mobile/v1/track/baseInfo?trackId=` | 声音页 `Referer` + 可选 `Cookie` | 机房 IP 曾返回 `ret=999`，住宅 IP 待验 | 保留 `playPathAacv224 > 164 > 64 > 32` 容错 |
| 扫码登录 | `GET https://passport.ximalaya.com/web/qrCode/gen?level=L` 与 `GET /web/qrCode/check/<qrId>/<nowMs>` | 独立 ephemeral `URLSession`（`httpCookieStorage=nil`, `httpShouldSetCookies=false`） | 未真机验证 | `ret=0` 且 `Set-Cookie` 含 `1&_token` 才算成功（成功判定优先）；`ret=32000` 且 `msg` 为空为等待扫码，`ret=32001` 为二维码过期；本地 `sessionToken(UUID)` + `expiresAt(~180s)` 防止刷新串话 |
| 当前用户/健康检查 | `GET https://www.ximalaya.com/revision/main/getCurrentUser` | `xm-sign` + `Cookie` | 头像字段名未真机验证 | `ret=200` 解析 `uid`/`nickname`/`isVip`/`vipExpireTime`/`isLoginBan` 及容错头像键；`ret=401` 判登录失效 |
| 我的订阅（只读） | `GET https://www.ximalaya.com/revision/my/getSubscriptionSynthesize?pageNum=&pageSize=` | `xm-sign` + `Cookie` | 未真机验证 | 只读展示订阅专辑分页列表，本版不写回订阅/取消订阅 |
| 收藏声音（只读） | `GET https://www.ximalaya.com/revision/my/getLikeTracks?pageNum=&pageSize=` | `xm-sign` + `Cookie` | 未真机验证 | 只读展示收藏声音分页列表，本版不写回收藏/取消收藏 |
| 关注主播（只读） | `GET https://www.ximalaya.com/revision/user/following?uid=&page=&pageSize=` | `xm-sign` + `Cookie` | 未真机验证 | 先由资料缓存或 `getCurrentUser` 取 `uid`，只读展示关注主播列表 |
| 主播公开专辑 | `GET https://www.ximalaya.com/revision/user?uid=`（一次返回首批，本地切片翻页，不臆造分页端点） | `xm-sign` + 主播页 `Referer` + 可选 `Cookie` | 未真机验证 | 解析 `pubPageInfo.pubInfoList[]`；主播资料字段缺失时回退传入锚点信息，不编造数据 |

## 2. 登录方式、Cookie 校验与资料同步

- **扫码登录（已启用，`XimalayaQrLoginEndpoints.isEnabled = true`）**
  - 「第三方平台登录」、启动引导页 `OnboardingView` 及「我的 → 喜马拉雅」均支持喜马拉雅扫码登录，复用存图到相册、覆盖已有凭据二次确认、`flowGeneration` 与本地 `sessionToken(UUID)` 防串话校验。
  - 二维码有效期约 180 秒，过期显示刷新按钮；扫码轮询使用关闭自动 Cookie 存储的 ephemeral `URLSession`，从原始 `Set-Cookie` 头完整提取并拼接保存至 Keychain。
  - 登录成功后立即请求 `getCurrentUser` 同步昵称、头像与 `uid` 到 `PlatformProfileStorage`，并在「我的」头像/昵称来源中支持自动与手动选择喜马拉雅。
- **手动 Cookie 粘贴校验与健康检查**
  - 粘贴喜马拉雅 Cookie 点击保存前，先调用 `getCurrentUser` 在线校验：有效才写入 Keychain 并同步资料；401/无效或网络异常均不保存并给出明确中文提示（保留已有凭据覆盖确认）。
  - 账号页对已保存喜马拉雅凭据提供「检查登录状态」按钮与健康徽标（未检查 / 有效 / 有效·VIP / 已失效），失效时引导重新扫码。

## 3. 权益与解析路由策略

- **仅走喜马拉雅直链**：`Resolver` 对 `.ximalaya` 提前分支，**绝不进入** LX 自定义音源脚本、跨平台音乐竞速或 GD 音乐台回退。
- **权益以服务端为准（绝不绕过付费墙）**：
  - 免费声音及付费专辑中的免费集（`isFree=true` 或 `isPaid=false`）未登录即可播放。
  - `isAuthorized` / `userPermission` / `albumHasBuy` / `isVipFree` 任一由服务端放行且返回有效播放链即可播。
  - `isAuthorized=false` 或付费声音无可用链时，明确区分「未登录」与「已登录但未购买/非 VIP」抛出人话中文错误，不暴露底层 `ret` 码（技术码仅记入日志）。
- **长音频重解析与本机续播**：
  - 长音频直链过期失败时，喜马拉雅最多支持 5 次受限重解析（`XimalayaDirectRefreshPolicy`）并从 `pendingPosition` 续播；确认起播后重置重试次数；一起听房间与本地文件不触发。
  - 按 `trackId` 持久化本机续播位置（`XimalayaResumePositionStore`）：`< 5 秒` 或接近结尾（剩余 ≤ 5 秒或进度 ≥ 98%）不保存，播完自动清除；再次播放自动续播，手动拖动进度以手动为准。
  - 网页端无云端收听历史同步接口，「我的 → 喜马拉雅 → 历史」明确标注为「本机记录」并展示续播进度。

## 4. 下载与本地音频缓存全关策略

为遵守平台音频使用边界，喜马拉雅声音全链路关闭下载与音频落盘缓存：
- `Resolver` 在 `mode == .download` 时直接抛出 `XimalayaError.downloadDisabled`。
- `DownloadStore` 入口与 `DownloadQueuePlanner` 拒绝 `.ximalaya` 入队；重启 `restore()` 自动剔除历史遗留的喜马拉雅下载条目并清理其音频文件、旁挂歌词与 `.resume` 数据。
- `CacheStore` 对 `ximalaya:` 前缀拒绝读、写与远端缓存（`cachedFileURL` / `cacheRemoteAudio` / `storeFile`），初始化自动清理遗留条目。
- `AudioPlayerManager` 播放喜马拉雅时 `cacheKey = nil`（不走流缓存）、不预取下一首喜马拉雅声音、不读取本地已下载或音频缓存文件。
- 歌曲行与播放器更多菜单隐藏「导出已下载音频文件」。
- `NLA`（`NlaAudio` / `NlaController`）禁止拉取喜马拉雅音频及执行逐字对齐。
- 封面图片缓存（`CoverImageCache`）与声音文稿读取不受影响。

## 5. 声音文稿（不做跨平台歌词匹配）

- `LyricsClient` 对 `.ximalaya` 提前返回声音静态文稿（`draft` 优先、`richIntro` 次之，清洗 HTML），**不查** `FinalLyricsCache` 跨平台缓存、**不进入** `matchLyrics` 跨平台歌词竞速、忽略手工 LRC 覆盖。
- 歌词页针对喜马拉雅展示静态文稿阅读视图（不假装逐行/逐字同步滚动、不可点行 seek），无文稿时显示「暂无文稿」空态；隐藏/禁用歌词来源切换、显示模式切换、歌词偏移与手工编辑/候选下载入口。

## 6. 分享链接规则

- 声音：`https://www.ximalaya.com/sound/<trackId>`
- 专辑：`https://www.ximalaya.com/album/<albumId>`
- 主播：`https://www.ximalaya.com/zhubo/<uid>`
- 仅在 ID 为纯正整数时拼接公开链接；非数字 ID 返回 `nil`（仅分享文本）。

## 7. 未真机验证清单（待真机 / 住宅 IP 实测）

1. **扫码登录真机全流程**：验证 `passport.ximalaya.com/web/qrCode/gen` 返回的 PNG Base64 渲染、喜马拉雅 App 扫码确认、`check` 接口原始 `Set-Cookie` 合并头提取 `1&_token` 及过期刷新防串话。
2. **VIP / 已购声音播放与权益提示**：在已登录免费账号、VIP 账号、已购专辑账号及未登录 4 种状态下验证 `mobile-playpage/track/v3/baseInfo` 解密播放、付费专辑免费集免登录播放，以及无权益时的中文报错区分。
3. **住宅 IP 风控与 `xm-sign` v2**：在住宅 Wi-Fi / 蜂窝网络下验证新版 AES-128-CBC `xm-sign`（含 `0-9a-zA-Z` Base62 字母表）能否稳定通过搜索、专辑与直链校验且不误触 `riskLevel` 风控。
4. **主播搜索 `core` 参数与字段形状**：真机实测 `core=anchor` 与 `core=user` 哪个被线上接口接受，核对真实返回字段名与派生兜底行为。
5. **`getCurrentUser` 头像字段与只读个人中心接口**：核对真实账号下 `getCurrentUser` 的头像键名（`avatar` / `coverPath` / `headImg` 等）以及 `getSubscriptionSynthesize`、`getLikeTracks`、`user/following`、`revision/user` 分页行为。
6. **编译与 XCTest 实机运行**：当前 Linux 编写环境无 Xcode / `swiftc`，需在 macOS / Xcode 环境下执行完整构建与单元测试套验证。
