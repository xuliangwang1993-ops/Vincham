# Vincham Overlay Network — Flutter UI 与语音意图

分支 `feat/overlay-ui`，基线 `69c6086`（`/port-app/` 之外的改动只在
`apps/mobile/lib/overlay/`、`apps/mobile/lib/gate/gate_tab.dart`、
`apps/mobile/test/overlay_ui_test.dart` 与本文）。

## 这次交付什么

在现有 Gate 页的「操作授权」卡片之前新增一张「设备网络」卡片（`OverlayPanel`），
直接挂在 `GateTab` 的 `GateHubPanel.trailing` 里，不动 Gate 的声音锁、麦克风、
Gate Hub 服务列表和操作授权卡片，也不新增标签页。

卡片内容（精简，一屏内）：

| 区域 | 来源 | 说明 |
|---|---|---|
| 连接状态 | `vincham/overlay` 通道 `status` / `connect` / `disconnect` 返回的 `state` | 只认五个值：`disconnected` / `connecting` / `connected` / `disconnecting` / `error`；未知值一律按 `error` 显示 |
| 连接 / 断开 / 语音指令 按钮 | 同上 | 缺 profile 时「连接」禁用，不调用通道 |
| Gate 状态、虚拟网段、设备数、ACL 数 | 后端 `op=gate_network_status` | 复用 Phase 1 控制面接口 |
| 已授权设备：名称、虚拟 IP、SSH 地址、在线、ACL 数 | 后端 `op=gate_network`（`list_acls`，可选 `discover`） | 设备清单从有效 ACL 推导；有设备会话时再用 `discover` 补 IP / SSH 端口 / 在线状态 |
| ACL 列表 | 同上 `list_acls` | 显示有效/总数、from → to、service、过期时间；默认拒绝时显示「ACL：无规则（默认拒绝）」 |
| 撤销授权 | 后端 `op=gate_network`（`revoke_acl`） | 必须先弹确认框；无设备会话时提示并禁用 |

## 与 iOS 的通道约定（已在方法通道层对齐）

- 通道名：`vincham/overlay`（`MethodChannelOverlay.channelName`）。
- `connect` 参数是 map，且**只**含 `profileId`（`{'profileId': id}`），
  不传私钥、不传配置内容；`profileId` 先按 iOS 同款规则校验
  （1–128 个 ASCII 字母/数字/`.`/`_`/`-`），不合法直接返回 `invalid_profile_id`，不调用通道。
- `disconnect`、`status` 不带参数。
- 每次返回 map，`state` ∈ `disconnected` / `connecting` / `connected` /
  `disconnecting` / `error`；附带 `ok`、`code`、`message`、`profileId`。
- 缺通道（`MissingPluginException`，例如当前 Linux / Android / Web 构建）
  返回 `channel_unavailable`，`channelAvailable=false`，状态固定为 `error`，
  **不会显示已连接**。
- 缺配置（本机没有 `soundtitle/overlay-profile.json` 或内容不合法）：
  显示「未配置（未连接）」，连接按钮禁用，不调用 `status`。

本仓库（overlay-ui 树）里 Dart 侧只保存 `profileId` 引用，不读、不写、不转发
任何私钥；`overlay-profile.json` 如果出现 `privateKey` / `private_key` /
`preSharedKey` / `pre_shared_key` 字段会被判为不合法并忽略。真正的 profile
（含 WireGuard 私钥）由 iOS 侧 Keychain 保管（见并行分支 `feat/overlay-ios`）。

## 语音意图

`overlay_voice.dart` 是纯函数解析器，只认固定词表，不拼接 shell 命令：

| 说法（示例） | 意图 | 行为 |
|---|---|---|
| 连接设备网络 / 连接 overlay / 打开 vincham 网络 | `connect` | 先确认，再调用通道 `connect(profileId)` |
| 断开设备网络 / 断开 / 关闭 overlay | `disconnect` | 先确认，再调用通道 `disconnect()` |
| SSH 到 linux-server / ssh linux-server | `ssh` | 只在**已授权且已发现**的设备里查找；未授权、缺 IP、缺端口分别明确提示；确认后只打开 `ssh://ip:port` |
| 撤销对 linux-server 的授权 | `revokeAuthorization` | 授权变更：弹确认框，确认后逐条 `revoke_acl` 并刷新 |
| 新增授权（授权 X） | 不支持 | 明确提示「新增授权暂不支持语音，请在设备列表中手动确认」 |
| 含 `; | & $ \` > < ( ) \`、sudo/rm/sh/bash/curl/wget 等 | 不支持 | 明确提示「只支持设备网络语音意图，不接受任意命令」，不执行任何动作 |
| 其它 | 不支持 | 明确提示可用指令 |

平台没有语音识别时（非 Web、非注入 `listen`），退化到弹窗输入文本，
文案如实写明「此平台暂未接入语音识别，请输入指令文本」。

SSH 只通过系统打开 `ssh://<虚拟IP>:<SSH端口>`：iOS 走已有的
`vincham.port/deep_link` 的 `openUrl`（`PortNativeChannels.openReturnUrl`），
其它平台回退到 `openExternalUrl`；打不开时提示「无法在此平台打开 SSH：…」。
应用内不执行任何命令，也不会伪造「SSH 已登录」。

## 文件

- `apps/mobile/lib/overlay/overlay_channel.dart` — 状态枚举、通道返回解析、profile 配置模型
- `apps/mobile/lib/overlay/overlay_channel_client.dart` — `vincham/overlay` 方法通道封装与 `profileId` 校验
- `apps/mobile/lib/overlay/overlay_network_api.dart` — 复用 `gate_network_status` / `gate_network`（`list_acls`、`discover`、`revoke_acl`）
- `apps/mobile/lib/overlay/overlay_profile_store.dart` — 本机 profile 引用读写（拒绝含密钥字段的文件）
- `apps/mobile/lib/overlay/overlay_voice.dart` — 语音意图解析（纯函数）
- `apps/mobile/lib/overlay/overlay_panel.dart` — Gate 页「设备网络」卡片
- `apps/mobile/lib/gate/gate_tab.dart` — 在 `GateHubPanel.trailing`、操作授权卡片之前接入 `OverlayPanel`
- `apps/mobile/test/overlay_ui_test.dart` — 32 个测试（通道契约、API 复用、profile 存储、语音解析、界面行为）

## 验证命令与结果

在 `apps/mobile` 下（本机 `/opt/flutter-sdk` 对当前用户只读，因此使用同版本
`Flutter 3.50.4 / Dart 3.14.4` 的可写副本 `/home/alma/.local/share/flutter-sdk-local`
执行 `flutter pub get --offline` 之后）：

```sh
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
```

- `dart format --output=none --set-exit-if-changed lib test`：通过（0 changed）
- `flutter analyze`：`No issues found!`
- `flutter test test/overlay_ui_test.dart`：`32 passed`
- `flutter test`（全量）：`187 passed`

## 已知限制

- 只改 Dart UI / 测试 / 文档；Rust `gate_network`、iOS、主工作树、PR6 未改。
- 当前 `gate_network` 控制面没有「列出设备」操作（`network_status` 只给数量，
  `list_acls` 只给设备 id）。设备清单因此从有效 ACL 推导；虚拟 IP、SSH 端口、
  在线状态只有配置了设备会话并调用 `discover` 才有，未配置时显示「未上报」，
  不编造。
- `OverlayNetworkApi` 走 `RemoteCore.baseUrl`（`VINCHAM_BACKEND`，默认
  `http://127.0.0.1:8766`）。未配置 profile 且没有设备会话时，面板不自动请求
  后端；点刷新会请求并如实显示「状态不可用」。
- 设备会话（`deviceId` + `sessionCredential`）只在内存中，本次没有接登录/获取
  会话的流程，因此真机上的 `discover` / `revoke_acl` 需要由宿主注入
  `OverlayNetworkApi.session`；没有会话时页面只用 `list_acls` 展示，撤销入口不出现。
- 语音识别依赖平台已有的 STT（Web Speech API / 注入的 `listen`）；Linux 桌面
  本次没有 STT，只走文本输入兜底。
- SSH 只打开 `ssh://` 链接，是否真的连通取决于 overlay 数据面（WireGuard）和
  设备侧 sshd，本 UI 无法验证。
- 自动化测试只覆盖 Dart 层（含 MockClient 模拟的 `gate_network` 响应），没有
  真机 / 模拟器运行，也没有对真实 iOS 通道做端到端验证。
