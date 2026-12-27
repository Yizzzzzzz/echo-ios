# 局域网一起听 v9 页面接线

入口在 `Echo/Player/LanListenTogetherManager.swift`。页面用同一进程内的单例。所有接口均为 Echo target 内部接口。会话对象是 @MainActor final class LanListenTogetherManager: ObservableObject。公开操作同步返回，网络和播放器异步完成。页面观察 @Published 或其 $ 属性，计算属性随所属对象的 objectWillChange 刷新。没有单次完成回调。后台线程调用时先切到 MainActor。

```swift
@MainActor
struct NearbyRooms: View {
    @ObservedObject private var lan = LanListenTogetherManager.shared

    var body: some View {
        ForEach(lan.nearby) { room in
            Button(room.name) { lan.join(room) }
                .disabled(lan.active)
        }
        .onAppear { lan.startScanning() }
        .onDisappear { lan.stopScanning() }
    }
}
```

若页签会预加载，把扫描生命周期绑定到实际选中的局域网页签和页面可见性，离开页签调用 stopScanning()。切页、关 sheet 都保留当前会话。App.swift 在启动时调用 attachPlayer(_ player: AudioPlayerManager)，场景进后台调用 background()，回前台调用 foreground()。页面无需再注入播放器或维护计时器。

## 状态

下表均为 @Published，只有 deviceName 可外部写入，其他字段为 private(set)。Phase 是 LanListenTogetherManager.Phase，原始值 String，依次有 .idle、.connecting、.syncing、.connected、.reconnecting。

| 属性 | Swift 类型 | 用法 |
| --- | --- | --- |
| phase | Phase | 连接、对时、已连接、重连。仅 .idle 可建房或加入 |
| scanning / nearby | Bool / [LanDiscoveredRoom] | 正在浏览、按名称排序的房间列表 |
| deviceName | String | 可绑定 $lan.deviceName，持久化。建房或加入时去首尾空格，非空且 UTF-16 长度 ≤24。房内修改下次生效 |
| hosting / selfID | Bool / String? | 当前角色和本机 clientId。重连后 ID 可变 |
| address | LanAddress? | WS 地址，展示 address?.authority。建房后监听就绪才有值 |
| room | LanRoom? | 概览、房主、权限、成员、播放和独立下发的队列。重连时可保留上一张快照 |
| presentation / coverURL | LanSharedPresentation? / URL? | 当前共享歌词和封面。听众封面是临时文件，退出或换曲清理 |
| rttMs / nudgeMs | Double / Int | 本机平均往返时间和有符号微调，单位 ms。房主本机 RTT 为 0 |
| receivedBytes / totalBytes / sentBytes | Int64 | 当前资源经本机回环转发的音频字节、预计长度、房主 HTTP 服务累计发送音频字节（含本机）。Range 重读会重复计数，长度 0 表示未知 |
| pendingPlayback | Bool? | 已请求播放或暂停，等待权威房间状态确认 |
| lastQueueResult | LanQueueEditResult? | 最近一笔编辑回执，按 requestId 关联 |
| lastInPlaylist | Bool? | 最近一次匹配当前播放修订号的自然结束边界 |
| backgrounded | Bool | App 已切入后台 |
| error | LanError? | 当前错误，显示 errorMessage，关闭调用 clearError() |

只读计算属性如下。

| 属性或查询 | 类型 | 含义 |
| --- | --- | --- |
| active / synced | Bool | phase 非 idle / 已 connected。房主以本机时钟为准 |
| preparing / playing | Bool | 准备中 / 播放意图，含等待起播及尚未确认的请求。实际输出观察 AudioPlayerManager.isPlaying |
| readyCount / outputReadyCount | Int | 已装载 / 输出已准备。分母为 room?.members.count，包含房主 |
| canPlayPause / canSeek / canSetVolume | Bool | 播放暂停、进度与切歌、房间音量。含连接状态 |
| canSetVolume(for member: LanMember) | Bool | 设备滑杆是否可调。房主可调全部，听众可调自己，拥有音量权限时还可调房主 |
| backgroundWarning / errorMessage | String? | 暂停时的后台提示、可直接显示的错误横幅 |

进度条在 totalBytes > 0 时用 min(1, Double(receivedBytes) / Double(totalBytes))，未知长度展示传输量或不定进度。就绪判断只用 ready 和 outputReady。播放进度沿用 player.progress，房间的 positionSeconds 是调度锚点。

## 方法与生命周期

以下均为实例方法。除注明返回值外都返回 Void。

| 签名 | 行为 |
| --- | --- |
| startScanning() / stopScanning() | 仅按页面请求启动 Bonjour。停扫取消浏览和解析，清空列表，保留房主广播 |
| createRoom() | 当前播放队列和选中歌曲必须存在。从播放器取歌曲、队列、位置、循环与播放意图。权限沿用上次设置 |
| join(_ room: LanDiscoveredRoom) | 使用发现结果和预期房间 ID |
| join(address raw: String, roomID: String? = nil) | 手动输入 IPv4:端口或 [IPv6]:端口，也接受 ws 或 http 前缀。拒绝带用户信息的地址，统一连接 /ws |
| leave() / destroyRoom() | leave 对两种角色有效，房主离开即解散，destroyRoom 只处理房主。听众恢复原队列、位置、模式并暂停，房主保留房间队列并暂停 |
| play() / pause() / togglePlayPause() | 播控请求，主卡按钮推荐 togglePlayPause() |
| seek(to seconds: Double) / previous() / next() | 按秒跳转或切歌 |
| sync() | 已连接时请求立即同步。正在播放时可能触发全房重新准备 |
| setPermissions(_ permissions: LanPermissions) | 仅房主，传入完整值，持久化并广播。建议复制 room.permissions，修改单个字段再提交 |
| setVolume(_ value: Float, member: String? = nil) | 0...1，member 传 clientId，省略则把所有成员设置到同一增益。iOS 仅调整 App 内增益。滑杆建议节流到每秒 10 次以内 |
| nudge(_ delta: Int) | 相对毫秒数，按钮用 ±10、±50、±100，重置传 -lan.nudgeMs。正数提前、负数推迟，累计限制 ±2000，持久化。播放中等待 150 ms 合并点击后请求 REPREPARE |
| editQueue(_ edit: LanQueueEdit) -> String? | 带 @discardableResult。返回请求 ID 或本地拒绝时 nil。页面可仅展示队列。启用编辑时使用当前 baseRevision，等待房主回执与新快照，避免先改本地播放器 |
| clearError() | 清除横幅 |

播放器专用入口为 control(_ command: ListenTogetherCoordinator.Command)、failed(_ code: String, _ reason: String? = nil)、interrupted()、trackEnded()。只读 applying: Bool 表示正在应用房间队列。页面使用上表的方法。

## 模型

模型文件为 Echo/Core/LAN/LanModels.swift 和 LanSessionPolicy.swift。共享歌曲复用 Echo/Core/ListenTogetherModels.swift 的 LTWTrack。

- LanAddress 有 host: String、port: Int、authority: String、socket: URL?，可用 init?(_ raw: String) 校验。LanDiscoveredRoom: Identifiable 有 id: String（TXT room）、name: String、address: LanAddress。init?(txt: [String: String], service: String, address: LanAddress) 过滤非 v9、空或超长房间 ID。
- LanRoom: Identifiable 有 id、name 均为 String，members: [LanMember]、permissions: LanPermissions、volume: Float、playback: LanPlayback、queue: LanQueueState?。
- LanMember: Identifiable 有 id（等同 clientId）、clientId、username 均为 String，isAdmin: Bool、rtt: Double（ms）、volume: Float、ready 与 outputReady 均为 Bool，receivedBytes 与 totalBytes 均为 Int64。
- LanPermissions(playPause: Bool = true, seek: Bool = true, volume: Bool = false)。seek 同时控制切歌、进度和队列。旧端 next 与 seek 取交集，下发时两字段同值。
- LanPlayback 有 track: LTWTrack?、positionSeconds 与 executeAtMs 均为 Double、playing: Bool、revision: Int64、preparing 与 playAfterPreparation 均为 Bool。executeAtMs 是房主单调时钟，不能与 Date 比较。
- LTWTrack 有 stableKey、channelId、audioId、name、artist 均为 String，subAudioId、playlistContextId、album、coverUrl 均为 String?，durationMs: Int64。用 LTWTrack.lan(_ song: Song) 转换。房间内播放只使用授权资源，页面不要读取或构造直链。
- LanQueueState 有 revision: Int64、entries: [LanQueueEntry]、currentId: String?、repeatMode: Int（0 顺序到末尾，1 单曲，2 列表循环）、shuffleEnabled: Bool。LanQueueEntry: Identifiable 有 id: String 与 track: LTWTrack。重复歌曲用条目 ID 区分。
- LanQueueEdit 有 type: String、baseRevision: Int64 = 0、targetId 与 anchorId 均为 String?、ids: [String] = []、tracks: [LTWTrack] = []、currentIndex: Int?、placement: String?、repeatMode: Int?、shuffleEnabled: Bool?、requestId: String?。可选字段默认 nil。LanQueueEditResult 有 requestId: String、revision: Int64、code: String?，nil 表示成功。
- LanSharedPresentation 有 name、artist、album 均为 String，lyricOffsetMs: Int64，lyrics、translations、romanized 均为 [LanSharedLyricLine]，cover: LanFileResource?。每行 text: String、startTimeMs / endTimeMs: Int64、words: [LanSharedWordTiming]?、translation: String?。词包含 startTimeMs / endTimeMs: Int64、charCount: Int（UTF-16）。lines: [LyricLine] 可用于现有歌词视图。LanFileResource 有 mediaId、sha256、mimeType 均为 String 和 byteLength: Int64。

| 编辑类型 | 参数 |
| --- | --- |
| SELECT / STEP | targetId / placement 取 next、previous、next_force |
| INSERT / REPLACE_CURRENT | tracks 单首，INSERT 另传 placement 取 next 或 end |
| MOVE | targetId，placement 取 before、after、end、prepend，相对移动带 anchorId |
| REMOVE / REORDER | ids，重排必须包含当前全部条目各一次 |
| REPLACE | tracks、currentIndex，可同时带模式 |
| MODE | repeatMode 或 shuffleEnabled |
| INITIAL | 引擎建房时内部提交，页面不可用 |

## 互斥、错误与安全边界

ListenTogetherCoordinator.shared 是 @MainActor 单例。admission(_ target: ListeningRoute) -> ListeningAdmission，目标为 .cloud、.lan、.dlna，结果为 .allowed 或 .blocked(ListeningRoute)。拦截时可显示 result.errorDescription。它只判断跨模式冲突，同模式重复进入还需检查各自状态。查询 isInAnyRoom、isListener、canPlayPause、canSeek、isApplyingRemoteState 均为 Bool。协调器本身不发布变化，页面分别观察相应 manager。播放器 intercept(_ command: Command) -> Bool 返回 true 时已转发或拒绝，不能执行原本地动作。Command 包括 play、pause、toggle、next、previous、seek(Double)、select(Song, [Song]?)、move(IndexSet, Int)、remove(IndexSet)、clear、enqueue(Song, Bool)、mode(PlayMode)、unsupported。permitLocalAction() -> Bool 和 publish(_ type: String, position: Double? = nil) 保留云端许可与防回环逻辑。

LanError: LocalizedError, Equatable 的枚举值为 .busy、.name、.address、.discovery、.network、.destroyed、.source、.format、.queueLimit、.version、.unsupported、.metadata、.conflict(ListeningAdmission)、.remote(String)。后者保留协议 code，如 DENIED、STALE、AUDIO_FORMAT、LOAD_TIMEOUT、SYNC_FAILED。收到 Close 4000 结束会话，其他断线退避重连，对时完成主动 SYNC。版本不兼容直接退出。失去网络后可随时 leave() 取消重连。

Bonjour 广播 _neriplayer._tcp。服务发现和 WS、HTTP 均面向可信局域网，协议使用明文，知道地址的人可请求加入。每个成员获独立媒体令牌，退出撤销，凭据不进页面状态。HTTP 只按登记的资源 ID 取值。队列和播放帧清除文件路径、直链与封面链接。请勿把握手和媒体请求头写入日志。

## 协议与时序

- HELLO 在 5 秒内校验 v9、房间 ID 和设备名，WELCOME 下发媒体端口和令牌。房主是进程内成员，独占主控身份，外部 hostToken 无法提权。房主本机无需向自己做 NTP。听众每组两次探测相隔 25 ms，间隔误差 ≤5 ms，16 组取最小 RTT 的偏移和平均 RTT。对时后每 2.5 秒继续测量。
- LOAD_AUDIO_SOURCE 在 ROOM_EVENT.event 中。装载、定位完成及对时成功后回 AUDIO_SOURCE_READY。全员就绪后 LAN_ARM_PLAYBACK，preroll 成功再回 LAN_OUTPUT_READY。房主也要通过两道屏障。SCHEDULED_ACTION 使用相同的 serverTimeToExecute，iOS 用 host clock 扣除时钟偏移、输出延迟和 nudge。暂停中准备只需 READY。LAN_HOLD 作废旧任务。输出超时或首个同步失败升修订号发 intent=FALLBACK。普通装载超时暂停并报错。成员离开会暂停全房。
- 单帧 64 KiB，队列最多 2000 条、2 MiB，超出单帧按原始 UTF-8 每 32 KiB 切片后 Base64 编码。逐块 ACK，等 25 ms 发下一块，5 秒无匹配 ACK 断开，15 秒无新块清理重组。队列与控制帧独立发送，依赖未来条目的控制帧等快照。
- 房主本机直接提交初始队列与播放意图，通过本地 LAN_HOST_PLAY 发布资源。LAN_REQUEST_STEP 直接转 STEP 编辑。LAN_TRACK_FINISHED 由房主播放器触发，广播 LAN_TRACK_BOUNDARY。房主内部消息不开放给外部客户端。

## 未实现/降级

1. 本批无 LAN 页面，未改云端页面与服务器设置。没有真机或 Xcode 验证结果，跨端互通仍需联调。20–60 ms 是扬声器同步目标，未实测。AVPlayer 无 PCM 帧级同步，无蓝牙自动标定，nudge 可能让全房重新准备。
2. 房主需要可用的 IPv4 局域网接口。听众支持手动 IPv6，但 IPv6 单栈建房、带区域标识的链路本地地址、VPN、AP 隔离、Bonjour 权限拒绝需真机确认。清空代理配置无法保证绕过系统级隧道。
3. 完整缓存或下载文件在 1 GiB 内才计算 SHA-256。直接读取本地原文件或缓存文件，不复制不可变快照，文件被淘汰或改写时可能重新解析或失败。在线资源沿用当前链接或 Resolver，长度和 SHA 可空，无转码、HLS 分片代理、整曲下载或听众整曲验签。WebM 等不支持的编码回 AUDIO_FORMAT。房主只有已知来源能可靠解析，安卓新加的 YouTube、Subsonic 或缺平台原始参数的歌曲可能 SOURCE。未做安卓多候选无缝切源与完整的旧源回滚流程。
4. 房主的 INITIAL、START、START_PAUSED、LAN_HOST_STEP 在进程内直接执行，无独立房主 WS、主控重连交接或 INITIAL 回执重放。没有对外授权第二个主控。源发布使用 45 秒初始超时，准备心跳可延至最多 90 秒，未实现安卓主控完整音频预下载及对应的源准备进度。听众流式准备，无保证下载百分百的进度。队列只共享文字，当前曲目另发歌词和封面，未共享非当前曲目封面。
5. 只调 App 内增益。房间内固定 1 倍速，禁用律动 Tap、私人 FM 启动、本地单独切音源和重播。离开后暂停，进入房间会结束私人 FM 续拉。未复刻安卓休眠静音、按曲数睡眠和所有音频中断恢复策略。锁屏和后台暂停可能断线，房主进程挂起可能影响全房，不能保证后台保活。
6. 队列显示保留条目 ID。现有播放器的按歌曲点播接口只提供 Song，遇到重复曲目时可能选择第一条，页面点播请用 SELECT 并传条目 ID。房主拒绝队列外的 NEXT，新增歌曲先用 INSERT 或 REPLACE。曲目展示数据超过 8 MiB 或歌词校验失败时尝试只发送曲目信息和封面。封面转 PNG 超限则省略。网络流缺少可靠长度时，字节统计只代表回环流量。
