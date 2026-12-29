# Vincham Overlay Network — Flutter UI 与语音意图

分支 `feat/overlay-ui`，基线 `69c6086`（改动只在
`apps/mobile/lib/overlay/`、`apps/mobile/lib/gate/gate_tab.dart`、
`apps/mobile/test/overlay_ui_test.dart` 与本文）。

## 这次交付什么

在现有 Gate 页的「操作授权」卡片之前新增「设备网络」卡片（`OverlayPanel`），
直接挂在 `GateTab` 的 `GateHubPanel.trailing` 里。不动声音锁、麦克风、Gate Hub
服务列表和操作授权卡片，不新增标签页。

| 区域 | 来源 | 说明 |
|---|---|---|
| 连接状态 | `vincham/overlay` `status` / `connect` / `disconnect` 返回的 `state` | 只认 `disconnected` / `connecting` / `connected` / `disconnecting` / `error`；未知值按 `error` |
| 配置状态 | `vincham/overlay` `provision(profileId)` 返回的 `configured` | `true` 仅当原生 Keychain 有当前有效、签名正确的 profile；缺省不当作已配置 |
| 「配置 Gate」 | `vincham/overlay` `provision({profileId})` | 原生读受信 bootstrap/固定信任锚、注册设备、取会话、签发并校验签名配置后写入 Keychain；Dart 只收 `state` + `configured`（+ `expiresAtMs`） |
| 「连接 / 断开」 | `connect(profileId)` / `disconnect()` | `configured == false` 或无 profileId 引用时「连接」禁用；通道不可用/缺配置不显示已连接 |
| Gate 状态、虚拟网段、设备数、ACL 数 | 后端 `op=gate_network_status` | 复用现有控制面接口 |
| 已授权设备（来自 ACL） | 后端 `op=gate_network` `list_acls` | 从有效 ACL 推导 `to_device_id`、SSH 授权标记、ACL id 列表；**没有**虚拟 IP、SSH 端口、在线状态 |
| ACL 列表 | 同上 `list_acls` | 有效/总数、from → to、service、过期时间；默认拒绝时显示「ACL：无规则（默认拒绝）」 |

## 与 iOS 的只读核对结论（B 树 commit `9a20fc4`）

在 `vincham-overlay/overlay-ios` 只读核对了 `OverlayChannel.swift`、
`OverlayProvisioner.swift` 和 `docs/overlay-ios.md`：

- 通道名 `vincham/overlay`，方法 `connect` / `disconnect` / `status` / `provision`。
- `connect`、`provision` 都只读取参数 map 中的 `profileId`；`disconnect`、`status`
  不带参数。
- 每次返回 map，`state` ∈ 五个值；`provision` 总是带 `configured` (bool)，
  成功时 `configured: true` + `state`（多为 `disconnected`，绝不伪造 `connected`）
  + `profileId` + `expiresAtMs`；失败时 `state: error`、`ok: false`、`code`、
  `code` 为 `bootstrap_missing` / `enrollment_token_missing` / `authority_mismatch` /
  `authorization_invalid` / `route_authorization_denied` / `profile_invalid` 等。
- `provision` 的 bootstrap 来自 iOS App Group 容器
  `vincham-overlay-bootstrap.json` 或 App Group defaults
  `vincham.overlay.bootstrap.v1`（**由宿主原生/预配放置，不由 Dart 传**）。
  该文件含 `profileId`、`gateUrl`、`authorityPublicKey`、可选的一次性
  `enrollmentToken`、`displayName`、`kind`。文档写明：“writing the bootstrap file
  into the App Group container from the Flutter UI (C-line)” 未实现。
- 设备身份（Ed25519 + WireGuard X25519 私钥）只在 Keychain
  `device.<profileId>`；会话凭据在 Keychain `session.<profileId>`；
  受信 Gate 公钥在 `authority.<profileId>`。都不过 Dart。

### 边界（本分支强制执行）

- Dart 不接收、不保存、不传递 enrollment token、device 私钥、WireGuard 私钥、
  会话凭据或受信公钥。`OverlayProfileStore` 只存 `{profileId, displayName}`，
  文件里出现 `privateKey` / `private_key` / `preSharedKey` / `pre_shared_key` /
  `publicKey` / `enrollmentToken` / `sessionCredential` / `identity` /
  `authorityPublicKey` / `bootstrap` 任一字段即判为不合法并忽略。
- 界面不提供 enrollment token、私钥或会话输入框，也不把这些值显示出来。
- 若 bootstrap 需要 `enrollmentToken`，按 B 端约定只由宿主原生在首次注册时
  从 App Group 读取；Dart 界面不输入也不返回。

## 为什么没有 `discover` / `revoke_acl` / 设备 IP

- 旧版曾用注入的 `OverlayDeviceSession`（测试会话）调 `discover` 补 IP/SSH 端口，
  并在无会话时展示撤销按钮。按边界要求，会话不能由测试桩冒充，因此删除了该
  会话字段和所有 `discover` / `revoke_acl` 调用；也**不调用 `relay_state`**
  （那会无会话暴露全量设备表）。
- 真实设备会话只存在于 iOS 原生 Keychain；B 端没有把会话或设备发现结果返回
  Dart 的通道方法。因此 Flutter 侧目前只能看到 `list_acls` 里的设备 id 和
  SSH 授权标记，虚拟 IP、SSH 端口、在线状态显示「未上报」，不编造。
- 语音「SSH 到 X」：有有效 SSH ACL 但没有上报 IP/端口时，明确提示
  「已授权 SSH，但虚拟 IP / 端口未上报（需要真实设备会话），未打开 SSH」。
- 语音「撤销授权」：弹确认框写明「这是授权变更」，确认后如实提示
  「撤销授权需要在原生设备会话中完成，当前 Flutter 侧未接入会话入口」，
  不发伪请求、不假装成功。

## 语音识别到意图执行的接线

`OverlayPanel` 的「语音指令」按钮走 App 现有 `VoiceLockSpeech` 管线
（默认 `PlatformVoiceLockSpeech`：Web 用 Web Speech API；Android 用 Vosk 中文
`listenPhrase`；iOS 用原生录音 + `SFSpeechRecognizer` 的 `transcribeWav`；
Windows 用录音 + Port 后端识别；其它平台报告不可用）：

1. 调 `capture()` 得到 `SpokenAttempt`（`transcript` / `sttAvailable` / `message`）。
2. `sttAvailable == false`：在提示条显示 `message`（或「此平台暂未接入语音识别」），
   弹文本输入框作为等同语音转文字后的指令文本，继续同一条解析/确认路径；
   不会静默成功，也不会显示「正在听」卡住。
3. `transcript` 为空：提示「没有识别到语音…」并同样进入文本兜底。
4. `capture()` 抛错：提示「语音识别失败：…」并进入文本兜底（测试覆盖，不崩溃）。
5. 解析 `parseOverlayVoiceIntent(transcript)`，确认框顶部显示
   「识别到：<原始识别文本>」，再执行对应意图；取消则什么也不做。

| 说法（示例） | 意图 | 行为 |
|---|---|---|
| 连接设备网络 / 连接 overlay / 打开 vincham 网络 | `connect` | 未配置时直接提示「请先点配置 Gate」；否则确认后 `connect(profileId)` |
| 断开设备网络 / 断开 / 关闭 overlay | `disconnect` | 确认后 `disconnect()` |
| SSH 到 linux-server | `ssh` | 在 ACL 推导的已授权设备里查找；未找到→「没有对应 ACL 授权」；无 SSH ACL→「未获得 SSH 授权」；有 SSH ACL 但缺 IP/端口→如实提示未打开 |
| 撤销对 linux-server 的授权 | `revokeAuthorization` | 确认框显示「识别到」与授权变更说明；确认后提示需原生设备会话，不改状态 |
| 授权 X（新增授权） | 不支持 | 提示「新增授权暂不支持语音，请在设备列表中手动确认」 |
| 含 `; | & $ \` > < ( ) \`、sudo/rm/sh/bash/curl/wget 等 | 不支持 | 提示「识别到「…」：只支持设备网络语音意图，不接受任意命令」，不弹确认、不执行 |
| 其它 | 不支持 | 提示「未支持该指令。可以说：连接设备网络 / 断开设备网络 / SSH 到 <已授权设备>」 |

## 文件

- `apps/mobile/lib/overlay/overlay_channel.dart` — 状态枚举、通道返回解析（含 `configured`）、profileId 引用模型
- `apps/mobile/lib/overlay/overlay_channel_client.dart` — `vincham/overlay` 方法通道（`connect` / `disconnect` / `status` / `provision`）与 profileId 校验
- `apps/mobile/lib/overlay/overlay_network_api.dart` — 只调 `gate_network_status` 与 `list_acls`
- `apps/mobile/lib/overlay/overlay_profile_store.dart` — 仅 `profileId` 引用读写（拒绝密钥/令牌/会话字段）
- `apps/mobile/lib/overlay/overlay_voice.dart` — 语音意图解析（纯函数）
- `apps/mobile/lib/overlay/overlay_panel.dart` — Gate 页「设备网络」卡片与语音→意图→确认接线
- `apps/mobile/lib/gate/gate_tab.dart` — 在 `GateHubPanel.trailing`、操作授权卡片之前接入 `OverlayPanel`
- `apps/mobile/test/overlay_ui_test.dart` — 42 个测试

## 验证命令与结果

在 `apps/mobile` 下（本机 `/opt/flutter-sdk` 对当前用户只读，使用同版本
`Flutter 3.50.4 / Dart 3.14.4` 的可写副本 `/home/alma/.local/share/flutter-sdk-local`）：

```sh
dart format --output=none --set-exit-if-changed lib/overlay lib/gate/gate_tab.dart test/overlay_ui_test.dart
flutter analyze
flutter test
```

- `dart format ...`：通过（0 changed）
- `flutter analyze`：`No issues found!`
- `flutter test test/overlay_ui_test.dart`：`42 passed`
- `flutter test`（全量）：`197 passed`

测试覆盖：通道五状态解析与 `configured` 缺失处理、`provision`/`connect` 只传
`profileId`、无效 profileId 本地拒绝、缺插件→`channel_unavailable`、
`provision` 失败/成功/缺 `configured` 三种界面分支、无 profile 禁用入口、
无会话只调 `list_acls`（调用列表断言，不出现 discover/relay_state）、
语音识别成功→意图→确认→执行、取消、未识别语音、STT 不可用、STT 抛错、
空转录、任意命令拒绝、未授权 SSH、授权 SSH 缺 IP、撤销授权的确认与不伪造。

## 已核对与未完成依赖

**已与 B 只读核对**：通道名、四个方法名、参数只含 `profileId`、返回 `state`
与 `provision` 的 `configured`、`state` 五值、bootstrap 由 App Group 文件/默认键
提供、密钥与会话留 Keychain。

**未完成依赖（不伪造，需要其他线或真机）**：

1. **Bootstrap 写入入口（C 线可做但需 B 提供写 App Group 的通道）**：iOS 目前没有
   供 Flutter 写 `vincham-overlay-bootstrap.json` / defaults 的通道方法；本树被限制
   只改 Dart，因此无法从界面放置 bootstrap。没有它，`provision` 返回
   `bootstrap_missing`，界面如实显示「未配置」。
2. **设备会话/设备发现回传（B 线）**：`gate_network` 的 `discover` / `resolve`
   需要 device_id + session_credential，而会话只在原生 Keychain；需要 B 端新增
   受控的通道方法（例如返回已授权设备与虚拟 IP），否则 Flutter 只能显示 ACL 里的
   设备 id，无法展示 IP / SSH 端口 / 在线，也无法执行 `revoke_acl`。
3. **语音识别真机验证**：Dart 侧只验证了注入的 `VoiceLockSpeech` 与文本兜底；
   iOS `SFSpeechRecognizer` / Android Vosk / Web Speech 的真实识别结果未在本环境运行。
4. **跨端互操作**：所有测试使用 MockClient + Dart 假通道，**不是**真实 iOS 通道或
   真实 Gate 后的端到端结果；`provision` 成功路径在 iOS 需要 macOS/Xcode 与真实
   A 线 Gate（B 文档已列真机清单）。
5. **SSH 打开**：当前因缺 IP/端口不会打开 `ssh://`；待第 2 项提供数据后再接
   `openUrl`（iOS 已有 `vincham.port/deep_link`）。

## 已知限制

- 只改 Dart UI / 测试 / 文档；Rust `gate_network`、iOS、主工作树、PR6 未改。
- `OverlayNetworkApi` 走 `RemoteCore.baseUrl`（`VINCHAM_BACKEND`，默认
  `http://127.0.0.1:8766`）；无 profileId 引用时不自动请求，手动刷新才请求并如实报错。
- 自动化测试只覆盖 Dart 层，没有真机 / 模拟器运行。
