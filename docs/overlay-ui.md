# Vincham Overlay Network — Flutter UI 与语音意图

分支 `feat/overlay-ui`（改动只在 `apps/mobile/lib/overlay/`、
`apps/mobile/lib/gate/gate_tab.dart`、`apps/mobile/test/overlay_ui_test.dart` 与本文）。

## 固定通道契约

MethodChannel：`vincham/overlay`（`MethodChannelOverlay`）。
Dart 从不接收、保存或传递 enrollment token、device 私钥、WireGuard 私钥、
会话凭据或 bootstrap 文件。

| 方法 | Dart 发送参数 | 原生返回（Dart 解析的字段） |
|---|---|---|
| `connect` | `{profileId}` | `state` |
| `disconnect` | 无 | `state` |
| `status` | 无 | `state` |
| `provision` | `{profileId}` | `state`、`configured` |
| `overlayProfiles` | `{profileId}` | `configured`、`state`、`devices` |
| `revokeCurrentProfile` | `{profileId, deviceId}` | `state`、`ok`、`revoked`、`configured`、`code`/`message` |

- `state` 只认 `disconnected` / `connecting` / `connected` / `disconnecting` /
  `error`；未知值一律按 `error`。
- `overlayProfiles` 的 `devices` 元素解析以下只读字段（B 端 `4a3ebdd` 同时发
  别名，两种都兼容）：
  - `deviceId`（或 `device_id`）
  - `displayName` / `display_name` / `display`（显示名；为空则用 deviceId）
  - `virtualIp` / `virtual_ip` / `ip`（虚拟 IP；缺或 null 显示「未上报」）
  - `sshPort` / `ssh_port`（SSH 端口；缺或 null 显示「未上报」）
  - `allowsSsh` / `allows_ssh`（true 已授权，false 未授权，null 未上报；
    或从 `services` 里的 ssh 项推断）
  - `online`（bool 或 null）、`revoked`（bool，null 视为 false）、
    `aclIds` / `acl_ids`、`isCurrentDevice` / `self`
- 缺通道（`MissingPluginException`）返回 `channelAvailable=false`、
  `state=error`、`code=channel_unavailable`、`configured=false`，界面显示
  「通道不可用（未连接）」，绝不宣称已连接。
- 无 profileId 引用时：显示「未配置（未连接）」「配置状态：未配置」，
  连接与配置入口禁用，不调用通道。

## 界面行为

- 「配置 Gate」调用 `provision(profileId)`，用返回的 `configured` 更新配置状态
  并刷新 `overlayProfiles` 设备列表。bootstrap 由**已受信原生宿主**预配到
  App Group（iOS 读取 `vincham-overlay-bootstrap.json` 或 App Group defaults），
  界面不提供任何 enrollment token、私钥或会话凭据输入框，也不返回它们。
- 「连接」仅在 profileId 存在且 `configured != false` 时可点。
- 设备区「设备与路由（原生会话）」数据来自 `overlayProfiles` 返回的 `devices`：
  显示 IP（未知显示「未上报」）、SSH（未知端口显示「未上报」，未授权显示
  「未授权」）、在线/离线、ACL 数。
- 「撤销」只对 `isCurrentDevice: true` 且未撤销的当前 profile 自身设备出现。
  点击后弹确认框（说明「仅限该 profile 自身的设备」）：
  - 确认后调用 `revokeCurrentProfile(profileId, deviceId)`；
  - **成功**（`ok == true` 且 `state != error`）：提示已撤销，随后调用
    `status` + `overlayProfiles` 刷新为真实状态（B 端此时已清理本地授权，
    `configured` 变 false）；
  - **失败**：提示 `撤销失败：<原生 message/code>`，**不覆盖原有真实设备列表
    和连接状态**，随后重新从 `status` + `overlayProfiles` 拉取真实状态；
    原生失败（`ok == false` 或 `state == error`）即使返回 `devices: []` 也不覆盖
    同一 profile 已知的真实列表：保留上次成功列表并显示「上次刷新失败，以下为上次的
    真实设备列表（已过期、未更新）」（`overlay-devices-stale`），且过期期间隐藏撤销按钮；
    仅当 `ok == true` 且 `state != error` 且 `devices` 非 null 时才把它当作权威列表替换
    （包括真正为空时显示「暂无可显示的设备」）。首次加载就失败且没有旧列表时，显示空态并
    提示「设备列表刷新失败，暂无更新后的数据」。
- 语音「撤销对 <当前设备|本机|deviceId> 的授权」同样只能匹配 `isCurrentDevice`
  的条目；匹配到其它设备明确提示「只能撤销该 profile 自身的设备」。

## 语音接线

「语音指令」调用 `VoiceLockSpeech`（默认 `PlatformVoiceLockSpeech`：Web Speech /
Android Vosk / iOS 录音+SFSpeechRecognizer / Windows Port 识别）：

- 有 `transcript`：交给 `parseOverlayVoiceIntent`；确认框顶部显示「识别到：「…」」，
  确认后才执行；取消不执行。
- `sttAvailable == false`、空转录或 `capture` 抛错：如实提示原因，并弹出文本输入框
  走同一解析/确认路径。
- 不支持或含 shell 元字符（`; | & $ \` > <` 等）的命令：明确提示「不接受任意命令」
  或「未支持该指令」，不弹确认、不执行任何动作。

## 与 B 的只读核对结论

只读核对 B 树提交 `4a3ebdd`（`feat(overlay-ios): overlayProfiles and
revokeCurrentProfile native operations`）：
- `OverlayChannel.swift` 已实现 `overlayProfiles` 和 `revokeCurrentProfile` 两个方法名，
  参数检查与上述一致。
- `OverlayProvisioner.overlayProfiles` 返回 map 含 `configured`、`deviceId`、
  `devices`、`state`、`ok`；失败时 `configured` 反映是否仍有有效配置，`devices: []`。
- `OverlayAuthorizedDeviceList.build` 设备项含 `deviceId`、`display`、`displayName`、
  `ip`、`virtualIp`、`sshPort`、`online`、`allowsSsh`、`aclIds`、`revoked`、
  `isCurrentDevice`；Gate 没上报的字段为 null（本实现显示为「未上报」，不猜）。
  当前 profile 自身设备总是放第一项并标 `isCurrentDevice: true`。
- `OverlayProvisioner.revokeCurrentProfile` 校验 `deviceId` 必须是本 profile 的
  本机设备（否则 `not_own_device`），在 Gate 上撤销当前设备并在成功后删除本地
  profile / session / device identity 并断开隧道，返回 `revoked: true`、
  `configured: false`、真实 `state`；失败返回 `revoked: false`、`configured` 为
  当前真实值、`state: error` 和 `code`/`message`。与 C 端解析、成功刷新、失败保留
  真实状态的处理一致。

## 测试与真实结果

在 `apps/mobile` 下（使用 `/home/alma/.local/share/flutter-sdk-local`）：
- `dart format --output=none --set-exit-if-changed lib/overlay lib/gate/gate_tab.dart test/overlay_ui_test.dart`：0 changed
- `flutter analyze`：No issues found!
- `flutter test test/overlay_ui_test.dart`：40 passed
- `flutter test` 全量：195 passed

本提交（在 `7fdb061` 基础上）补回用户可见必要回归测试（provision 缺 `configured`、
`connect` 失败显示未配置、语音未配置拒绝、语音 connect 取消、`allowsSsh` false/未知的
列表与语音提示）并合并重复的测试项；未补旧 HTTP `gate_network` 测试。同时实现原生失败
`devices: []` 不覆盖已知列表并标注过期（见上）。

**重要**：以上测试全部使用 Dart 层 MockChannel / FakeOverlayChannel，验证的是契约
序列化、解析和界面行为，**不是**跨端联调成功。真机互操作仍需 macOS/Xcode、签名
和真实 A 线 Gate 下运行 B 的 iOS 原生通道。未完成依赖（真机验证、bootstrap 由宿主
原生放置、跨端端到端验收）仍待后续联调。
