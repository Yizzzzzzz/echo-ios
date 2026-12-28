# 喜马拉雅（Ximalaya）平台接入说明

> 验证时间：2026-12-28（非官方公开接口实测与代码接入）

## 1. 接口验证状态表

| 能力 | 接口路径 | 请求头 / 参数 | 本机实测状态 | 说明 |
| --- | --- | --- | --- | --- |
| 请求签名 | `xm-sign` 头 | `md5("himalaya-" + ms) + "(" + ms + ")" + 0..100` | 已验证 | 纯函数 `XimalayaClient.xmSign(nowMs:random:)` 生成 |
| 声音搜索 | `GET https://www.ximalaya.com/revision/search/main?core=track&kw=&page=&rows=&condition=relation&device=iPhone` | `xm-sign` + `Referer: https://www.ximalaya.com/` + 可选 `Cookie` | 机房 IP 风控未过（住宅 IP 待验证） | 机房 IP 返回 `{ret: 200, data: {reason: "risk invalid", riskLevel: 5}}`；解析兼容 `data.result.response.docs[]` / `data.tracks[]` 等形状，风控时抛出明确中文提示 |
| 专辑曲目 | `GET https://www.ximalaya.com/revision/play/v1/show?id=<trackId>&ptype=1` | `xm-sign` + `Referer` | 已验证（免登录） | 返回 `data.tracksAudioPlay[]`、`pageNum`、`pageSize`、`hasMore`；注意 `revision/play/album?albumId=` 免登录返回空列表，已弃用 |
| 声音详情 | `GET https://www.ximalaya.com/revision/track/simple?trackId=` | `xm-sign` + `Referer` | 已验证（免登录） | 返回 `data.trackInfo`（含 `isPaid`、`isVipFree`、`userPermission`、`richIntro`、`draft`）与 `data.albumInfo`（含 `isPaid`、`hasBuy`） |
| 音频直链 | `GET https://mobile.ximalaya.com/mobile/v1/track/baseInfo?trackId=` | `Referer` + 可选已登录 `Cookie` | 机房 IP 被限流未验证（`ret: 999`） | 按 `playPathAacv224 > playPathAacv164 > playUrl64 > playUrl32` 选流；`ret != 0` 或无直链抛明确中文错误，付费无权益提示登录/购买 |
| 扫码登录 | `https://passport.ximalaya.com/web/qrCode/gen` / `check` | 未验证 | 未验证（默认禁用） | 仅保留端点常量与占位模型（`XimalayaQrLoginEndpoints.isEnabled = false`），不提供假扫码路径 |

## 2. 登录方式与凭据管理

- **当前启用方式：Cookie 粘贴登录**
  - 在「第三方平台登录」页选择 **喜马拉雅**，点击「粘贴 Cookie」保存至系统 Keychain（账号键 `ximalaya`，域名白名单 `ximalaya.com`、`xmcdn.com`）。
  - 搜索（`SearchClient`）与直链解析（`Resolver.direct`）会自动读取已启用的喜马拉雅 Cookie 一并发送，用于降低风控概率及访问 VIP / 已购声音。
- **扫码登录现状**
  - 喜马拉雅 Web 扫码登录接口（`passport.ximalaya.com`）尚未在真实住宅网络环境完成全流程抓包与 Cookie 回写验证。
  - UI 不展示喜马拉雅扫码登录入口（并在账号页/扫码页明确提示「暂不支持扫码，请粘贴 Cookie 登录」），禁止伪造成功状态。

## 3. 文稿 / 字幕现状

- 喜马拉雅目前无公开、免登录的逐字时间戳字幕 API。
- `XimalayaClient.transcript(trackId:)` 尝试复用已验证的 `revision/track/simple` 返回字段：优先清洗 `trackInfo.draft`（声音文稿），其次回退 `trackInfo.richIntro`（声音简介）；两者均为空时返回 `nil`。

## 4. 第三方有声书源与解析路由说明

- **仅走本平台直链**：`Resolver` 对 `.ximalaya` 与 `.bilibili` 一致，在 `resolvePipeline` 提前分支只走本平台直链（`XimalayaClient.directURL`），**不进入** LX 脚本源、跨平台搜索竞速与 GD 音乐台回退，避免有声书误匹配到同名歌曲。
- **LX 脚本源 / GD 音乐台覆盖情况**：
  - 标准 LX 自定义音源脚本与 GD 音乐台均不覆盖喜马拉雅（`sourceCode == "xm"` 不在默认音乐平台白名单中）。
  - 本版不内置任何第三方有声书聚合源；若未来用户需要通过自定义音源扩展喜马拉雅，需自行导入明确支持 `xm` 的脚本并单独适配。

## 5. 待用户在真机 / 住宅 IP 下验证的清单

1. **搜索结果解析（免登录 & 登录后）**：在住宅 Wi-Fi / 蜂窝网络下搜索热门有声书，确认不再触发 `risk invalid`，并验证返回 JSON 形状与 `XimalayaClient.parseSearchTracks` 字段对齐（封面、主播名、专辑名、时长、`isPaid`）。
2. **免费声音直链播放**：验证 `mobile/v1/track/baseInfo` 在非机房 IP 下返回 `ret: 0` 及 `playPathAacv224/164/64/32` 实际可被 `AVPlayer` 播放（含 `Referer` 头校验）。
3. **付费 / VIP 声音权益校验**：
   - 未登录播放付费声音：确认弹出「该声音为付费或 VIP 内容，请先登录喜马拉雅账号或购买后重试」，不会伪造成功或回退跨平台音乐源。
   - 粘贴已登录 VIP / 已购账号 Cookie 后重放同一声音：确认 `Cookie` 正确附带并拿到完整直链。
4. **专辑曲目与文稿**：对真实 `trackId` 调用 `albumTracks(seedTrackId:)` 与 `transcript(trackId:)`，确认相对封面路径加载正常、文稿 HTML 清洗符合预期。
5. **扫码登录（后续迭代）**：抓包确认 `passport.ximalaya.com` 生成二维码、轮询状态码及登录态 Cookie 字段（如 `1&_token`）后再开启 `XimalayaQrLoginEndpoints`。
