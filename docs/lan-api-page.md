# 局域网一起听 UI 与核心 API 契约（`docs/lan-api-page.md`）

> **合并状态（batch-4-20261227）**：stub 已删除，面板已改绑真实核心 API（契约以 `docs/lan-api.md` 为准）。
> 映射要点：`isInRoom→active`（phase 非 idle）、`isHost→hosting`、`nearbyRooms→nearby`（LanDiscoveredRoom）、
> 成员取 `room.members`（username/isAdmin/ready/outputReady，`clientId==selfID` 为本机）、
> 权限为真实三项 playPause/seek/volume（无 autoPauseOnMemberChange，成员离开全房自动暂停）、
> 房间/成员音量滑杆拖动态本地草稿、松手才 `setVolume` 下发，`canSetVolume(for:)` 控制可调，
> nudge 调 `nudge(_:)`（正数提前），错误横幅读 `errorMessage` 并可 `clearError()`，
> 传输进度用 receivedBytes/totalBytes（房主累计 sentBytes），RTT 为 Double ms（房主本机）。
> Info.plist 已含 NSBonjourServices `_neriplayer._tcp` 与本地网络文案；project.yml 以 sources 目录自动收录新文件。
> 下文为 UI 轨道原始契约记录，保留备查；与真实 API 冲突处以上面映射与 lan-api.md 为准。

本文档定义 Echo iOS「一起听」双页签页面重构（UI 轨道）与局域网核心能力（Codex 核心轨道）之间的接口契约、线程模型、stub 边界及合并适配清单。

---

## 1. 本轨道文件清单

| 文件路径 | 变更类型 | 职责说明 |
| --- | --- | --- |
| `Echo/Views/ListenTogetherView.swift` | 重构 | 双页签（云端 / 局域网）卡片式页面，保留 `init(fromPlayer: Bool = false)` 与全部既有云端功能；自动切换活跃房间页签；右上角齿轮进设置子页；支持剪贴板邀请解析与自建服务器失败切回原作者服务器按钮。提供公共卡片组件 `ListenTogetherCard`。 |
| `Echo/Views/ListenTogetherSettingsView.swift` | 新增 | 一起听设置子页：服务器预设 / 自定义 URL / 连通性测试 / 默认昵称 / 身份 UUID 与重置确认；云端或局域网入房期间自动锁定服务器切换与 UUID 重置并展示原因。 |
| `Echo/Views/LanListenTogetherPanel.swift` | 新增 | 局域网面板 UI（未入房 / 已入房完整控件绑定）+ 同文件内隔离定义的 `LanListenTogetherManager` 及关联模型 stub。 |
| `docs/lan-api-page.md` | 新增 | 本文档（API 契约与合并清单）。 |

### 明确未改动的文件
- `Echo/Views/FullPlayerView.swift`、`Echo/Player/AudioPlayerManager.swift`、`Echo/Player/ListenTogetherManager.swift`、`Echo/Core/ListenTogetherClient.swift`、`Echo/Core/ListenTogetherModels.swift`（零改动，仅复用现有公开 API）。
- `Echo/Views/SettingsView.swift`（既有「一起听」入口进入 `ListenTogetherView`，通过右上角齿轮即可达 `ListenTogetherSettingsView`，无需修改）。
- `Echo/Info.plist`（Bonjour / 本地网络权限文案留给核心轨道添加）。

---

## 2. 数据模型与状态契约

当前 stub 定义位于 `Echo/Views/LanListenTogetherPanel.swift` 顶部（`// MARK: - LAN Listen Together Contract & Stub`）。合并时可将模型与管理器整体迁移至 `Echo/Player/LanListenTogetherManager.swift` 并移除 `LanListenTogetherPanel.swift` 中的 stub 段落，UI 层无需改名即可直接对接。

### 2.1 线程模型
- `LanListenTogetherManager` 严格标注 `@MainActor`（继承 `ObservableObject`，提供 `static let shared` 单例）。
- 所有 `@Published` 属性读写与 UI 调用的方法均在 `@MainActor` 上执行；核心轨道内部的网络、Bonjour 扫描、Socket/HTTP 传输与音频缓冲请在后台线程/Task 执行后切回 `MainActor` 更新状态。
- `LanConnectionState`、`LanNearbyRoom`、`LanMember` 均遵循 `Sendable` 与 `Equatable`，可跨并发域安全传递。

### 2.2 辅助模型

```swift
enum LanConnectionState: String, Equatable, Sendable {
    case disconnected   // 未连接
    case discovering    // 扫描中
    case connecting     // 连接中
    case connected      // 已连接
    case reconnecting   // 重连中
    case error          // 连接异常
    var displayName: String { ... }
}

struct LanNearbyRoom: Identifiable, Equatable, Hashable, Sendable {
    let id: String          // 唯一标识（如 Bonjour 服务名或 "host:port"）
    let name: String        // 展示房名 / 房主设备名
    let host: String        // IP 或主机名
    let port: Int           // 服务端口 (1...65535)
    let memberCount: Int?   // 可选成员数
    var addressText: String // "\(host):\(port)"
}

struct LanMember: Identifiable, Equatable, Sendable {
    let id: String          // 成员唯一标识
    let name: String        // 成员设备名
    let isHost: Bool        // 是否房主
    let isReady: Bool       // 当前曲目是否已缓冲就绪
    var volume: Float       // 0.0...1.0，仅表示本机 App 内该成员混音/同步增益
    let isSelf: Bool        // 是否为本机（UI 显示「本机」标签）
}
```

### 2.3 `@Published` 状态属性表

| 属性 | 类型 | 权限 | 语义与约定 |
| --- | --- | --- | --- |
| `isInRoom` | `Bool` | `private(set)` | 是否处于活跃局域网房间中；变化为 `true` 时主页面自动切至「局域网」页签，并禁用云端创建/加入与设置页服务器/UUID 变更。 |
| `isHost` | `Bool` | `private(set)` | 本机是否为房主；决定是否展示「房间权限」折叠卡及「解散房间 / 退出房间」文案。 |
| `isBusy` | `Bool` | `private(set)` | 是否正在执行建房/入房/连接等异步操作；为 `true` 时展示忙碌横幅并禁用冲突按钮。 |
| `isDiscovering` | `Bool` | `private(set)` | 是否正在扫描附近房间；控制「附近房间」标题栏的扫描指示器。 |
| `connectionState` | `LanConnectionState` | `private(set)` | 局域网会话连接状态枚举。 |
| `roomName` | `String` | `private(set)` | 当前房间名称（为空时 UI 兜底显示「局域网房间」）。 |
| `roomAddress` | `String` | `private(set)` | 房间直连地址（如 `192.168.1.10:48520`），高级折叠卡展示并支持点击复制。 |
| `deviceName` | `String` | 可写 `var` | 本机在局域网中展示的设备名，持久化至 `UserDefaults`（key `echo.lan.ltw.deviceName`），默认 `UIDevice.current.name`。UI 直接 `$manager.deviceName` 双向绑定。 |
| `nearbyRooms` | `[LanNearbyRoom]` | `private(set)` | Bonjour/局域网扫描到的附近房间列表。 |
| `members` | `[LanMember]` | `private(set)` | 房间成员设备列表（含 `isReady` 与本机 App 内 `volume`）。 |
| `roomVolume` | `Float` | `private(set)` | `0.0...1.0`，**仅调节本机 App 内房间播放增益，不修改系统音量**；UI 通过 `setRoomVolume(_:)` 写入。 |
| `isPlaying` | `Bool` | `private(set)` | 当前局域网房间是否处于播放状态，驱动播放/暂停按钮图标与文案。 |
| `currentTrackTitle` | `String` | `private(set)` | 当前正在同步播放的曲目标题（为空时不渲染）。 |
| `allowMemberControl` | `Bool` | `private(set)` | 房主权限开关：是否允许成员控制播放；UI 通过 `setAllowMemberControl(_:)` 写入。 |
| `autoPauseOnMemberChange` | `Bool` | `private(set)` | 房主权限开关：成员进出时是否自动暂停；UI 通过 `setAutoPauseOnMemberChange(_:)` 写入。 |
| `nudgeMs` | `Int` | `private(set)` | 当前本地同步微调偏移量，**单位毫秒（`ms`）**。正值表示向后/提前补偿的具体方向由核心同步时钟定义并在全端保持一致（建议与安卓一致：正值加快/前移播放位置，负值延后，范围 `-2000...2000`）。 |
| `rttMs` | `Int?` | `private(set)` | 与房主/节点的往返延迟（单位 `ms`），未测得时为 `nil`（UI 显示 `—`）。 |
| `transferProgress` | `Double?` | `private(set)` | 当前局域网音频传输进度（`0.0...1.0`），无进行中传输时为 `nil`（UI 隐藏进度条）。 |
| `transferBytesText` | `String` | `private(set)` | 累计或当前传输字节数的可读文本（如 `"12.4 MB"`，默认 `"0 B"`）。 |
| `errorMessage` | `String?` | 可写 `var` | 错误提示横幅文案（高优先级于 `statusMessage`）。 |
| `statusMessage` | `String?` | 可写 `var` | 普通状态提示横幅文案（如「已复制局域网房间地址」）。 |
| `canControlPlayback` | `Bool` | `private(set)` | 本机当前是否有权触发播放/暂停（房主为 `true`，听众随 `allowMemberControl` 变化）。 |

计算属性：`readyMemberCount: Int`（`members.filter(\.isReady).count`）。

---

## 3. 方法契约与生命周期

所有方法均为 `@MainActor` 同步入口（核心实现内部如涉及异步网络/IO，请在方法内部启动 `Task` 并管理取消与 `isBusy`）：

| 方法签名 | 语义与注意事项 |
| --- | --- |
| `startDiscovery()` | 进入「局域网」页签时由 `LanListenTogetherPanel.onAppear` 调用（以及点击刷新按钮时重启）。开始 Bonjour / 本地网络扫描；幂等，已在扫描时可忽略。 |
| `stopDiscovery()` | 离开「局域网」页签（切回云端页签或退出整个页面）时由 `LanListenTogetherPanel.onDisappear` 调用。**仅停止扫描，绝不能断开或退出已建立的活跃局域网房间 (`isInRoom == true`)**。 |
| `createRoom()` | 使用当前 `deviceName` 与播放器当前曲目创建局域网房间并启动本地广播/服务端。 |
| `join(room: LanNearbyRoom)` | 加入附近列表中的指定房间。 |
| `joinManual(address: String)` | 解析 `IP:端口` 并直连加入指定房间（需校验端口范围并给出明确 `errorMessage`）。 |
| `leaveRoom()` | 听众退出当前局域网房间并清理会话状态。 |
| `dissolveRoom()` | 房主解散当前局域网房间，通知所有成员并关闭服务端。 |
| `togglePlayPause()` | 切换播放/暂停；若 `!canControlPlayback` 应提示无权限且不改动播放状态。 |
| `syncNow()` | 立即触发一次进度/状态强制对齐。 |
| `setMemberVolume(id: String, volume: Float)` | 设置指定成员在本机 App 内的音频增益（clamp `0...1`），不影响系统音量。 |
| `setRoomVolume(_ volume: Float)` | 设置房间在本机 App 内的整体播放增益（clamp `0...1`），不影响系统音量。 |
| `setAllowMemberControl(_ allowed: Bool)` | 仅房主有效；更新权限并广播至成员。 |
| `setAutoPauseOnMemberChange(_ enabled: Bool)` | 仅房主有效；更新成员进出自动暂停策略。 |
| `nudge(byMs delta: Int)` | 增量调整本地同步偏移量（单位 `ms`），UI 提供 `-100/-50/-10/+10/+50/+100ms` 步进及归零按钮。 |

---

## 4. Stub 边界与替换点

### 当前 Stub 行为（UI 隔离）
- 仅用于保证编译可信与 UI 空态/错误态/绑定路径完整走通：
  - `startDiscovery()` / `stopDiscovery()` 仅维护 `isDiscovering` 与未入房时的 `connectionState`，**不伪造附近房间**（`nearbyRooms` 恒为空）。
  - `createRoom()` / `join(room:)` / `joinManual(address:)`（地址格式通过后）均设置明确 `errorMessage`：`局域网核心尚未接入（Codex 轨道实现中），暂无法建立局域网会话。`，**不假装连通、不构造假成员数据**。
  - 已入房态的全部 UI 控件（主卡、成员音量滑杆、房间音量滑杆、房主权限开关、高级微调与诊断、解散/退出确认弹窗）均已真实绑定上述属性与方法，核心接入后无需重写 UI。

### 合并替换步骤
1. 在 `Echo/Player/LanListenTogetherManager.swift`（或核心轨道指定文件）落地真实 `LanListenTogetherManager`、`LanConnectionState`、`LanNearbyRoom`、`LanMember`，保持上述类型名、属性名与方法签名一致。
2. 删除 `Echo/Views/LanListenTogetherPanel.swift` 中 `// MARK: - LAN Listen Together Contract & Stub` 至 `// MARK: - LAN Listen Together Panel UI` 之间的 stub 代码。
3. 若核心轨道新增额外权限开关或字段（例如音频压缩/传输模式），在 `LanListenTogetherPanel` 的 `inRoomContent` 对应折叠卡中追加绑定即可。

---

## 5. 互斥与合并适配清单

- [ ] **三方互斥协调层（云端 / 局域网 / DLNA）**：
  - 本轨道已在 UI 层完成 **云端 ↔ 局域网** 双向互斥：云端 `ListenTogetherManager.shared.isInRoom == true` 时禁用局域网创建/加入并提示；局域网 `LanListenTogetherManager.shared.isInRoom == true` 时禁用云端创建/加入并提示；任一入房时 `ListenTogetherSettingsView` 禁用服务器切换与 UUID 重置。
  - 合并阶段需在协调层引入统一 `isInAnyRoom`（并与 `DlnaCastManager` 投屏状态联动互斥），同时在核心方法 `createRoom`/`join` 入口做防御性校验，避免深链或快捷入口绕过 UI 互斥。
- [ ] **`Echo/Info.plist` 本地网络权限与 Bonjour 声明**（由核心轨道添加，本轨道未改动 `Info.plist`）：
  - 补充 `NSLocalNetworkUsageDescription`（说明用于发现与连接同一局域网下的一起听房间）。
  - 补充 `NSBonjourServices`（填入核心轨道选定的 `_echo-ltw._tcp` 等服务类型）。
- [ ] **播放器挂载与后台保活**：
  - 在 `App.swift` / `AudioPlayerManager` 启动路径为 `LanListenTogetherManager.shared` 注入 `AudioPlayerManager`（类似 `ListenTogetherManager.shared.attachPlayer(_:)`）。
  - 验证 App 切后台及返回前台时 `stopDiscovery()` 不误断活跃局域网房间。
- [ ] **工程文件同步**：
  - `project.yml` 使用 `sources: [Echo]` 自动收录 `Echo/Views/` 下新增文件；若合并分支包含预生成 `.xcodeproj`，请运行 `xcodegen generate` 刷新工程索引。
