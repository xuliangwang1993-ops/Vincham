# Vincham 页面职责边界（Control / Gate / Port / Setting）

适用范围：`apps/mobile`（Flutter，四个底部标签页）。本文按 Martin 的决定划分职责：
**Gate 管锁、管麦、管 MCP；Port 只管验证码读取和 Port 登录；Setting 只调通用参数；Control 不变。**

## 一览

| 标签 | 职责 | 不负责 |
| --- | --- | --- |
| Control | 身份中枢：红黄绿钥匙、声纹状态、暂停/吊销钥匙、审计链校验 | 不变 |
| Gate | 声音锁、麦克风、MCP / 服务连接、操作授权入口 | 验证码读取、Port 登录界面 |
| Port | TOTP 账号与读码、统一 2FA 核验、导入 / OCR、Port 登录 | 麦克风、MCP 连接、服务搜索 |
| Setting | 通用阈值（声纹阈值、活体阈值）和只读参数 | 口令设置、Port 登录 |

## Control（不变）

- 文件：`lib/pages/vincham_shell.dart` 中的 `_ControlTab`、`_KeyPanel`、`_StatChip`。

## Gate：锁、麦、MCP

页面：`lib/gate/gate_tab.dart`（`GateTab`），从上到下：

1. **声音锁**区块：`lib/gate_lock/gate_voice_lock_settings.dart`（`GateVoiceLockSettingsCard`）。
   设置 / 修改 / 关闭口令（修改和关闭要先读出当前口令）、模糊匹配阈值、闲置重新上锁时间、开锁时是否核对声纹。
   这里不再包含 Port 登录。
2. **麦克风栏**：`lib/gate/gate_hub_panel.dart`（`GateHubPanel`，由原 `lib/pages/port_main_page.dart` 移来）。
   显示占用情况，支持短按交麦、长按打开页面、语音切换、收回麦克风；Windows 上合并注册表检测。
3. **已连接服务**（Gate Hub，含最近心跳、问题标记）。
4. **可连接的服务**：搜索 + 按分类，点击后经 Gate Hub 登记并探测。
5. **自定义连接**：名称 + MCP 地址 + 是否支持麦克风。
6. **操作授权**：钥匙状态说明 + “查看只读 readiness”链接（`/gate-readiness`）。

服务列表只保留一份：以 Gate Hub 的“已连接服务”为准。原来 Gate 标签上的 Rust 核心
“MCP 桥接 Agent”列表移到只读 readiness 页（`lib/pages/gate_readiness_page.dart`，
“Rust 核心 MCP 桥接 Agent”卡片），作为 MCP / IPC 就绪信息展示，不再和 Gate Hub 列表并列。

锁屏本身：`lib/gate_lock/gate_voice_lock_host.dart` 包住整个应用，锁定时盖住所有路由。
深链 `vincham://` 由 `lib/gate_lock/deep_link_lock_queue.dart`（`DeepLinkLockQueue`）处理：
锁定期间（或锁的存储状态尚未读出时）先排队，解锁后按到达顺序打开 Port 验证页，
因此锁定时验证页不会在锁屏下面打开，也不会开始录音。

Gate Hub 连接失败时，Gate 页顶部显示错误条。HTTP 401/403 时明确写出
“Gate Hub 未连接（HTTP 401 未授权）”，不会静默显示为空列表。
（原生 PC / 手机端访问 `/port-app/hub/` 被 nginx Basic 登录挡住而返回 401，这是服务端问题，本次不改服务端。）

## Port：验证码读取 + Port 登录

页面：`lib/port/port_page.dart`（`PortPage`），由原来没有挂到标签栏上的 `_PortTab` 恢复而来：

- TOTP 账号列表与读码（`TotpReadPage`）、粘贴 `otpauth://` 链接（`/totp`）；
- “登录 / 二次认证”（`/account`，SoundTitle 账号登录）；
- 统一 2FA 核验（`/port/verify`）；
- 扫码 / 截图导入 & OCR（`/port/import`）；
- **Port 登录**：`lib/gate_lock/port_session_login_panel.dart`（`PortSessionLoginPanel`），
  使用 `PortSessionStore`。从 Setting 的声音锁卡片移到这里，作为 Port 的登录区块；
- Key Safe 占位卡片（原 `_PortTab` 内容，保留）。

已从 Port 移除：麦克风栏、已连接服务、服务搜索、自定义连接。
原来标签栏上的 `PortMainPage` 已移到 Gate，旧的重复实现已删除。

## Setting：只调通用参数

- 文件：`lib/pages/vincham_shell.dart` 中的 `_SettingTab`。
- 声纹阈值、活体阈值、只读的模型端点和哈希参数、保存设置。
- “Gate 声音锁”只是一个入口卡片（`_GateVoiceLockLink`），显示是否开启，点击后切到 Gate 标签并滚动到“声音锁”区块。
  Setting 里没有口令界面，也没有 Port 登录。

## 允许的依赖

- Gate 的声音锁 → Port 后端（服务依赖）：Windows 上用 Port 后端把读出的口令转成文字，各平台用它核对声纹，
  凭据是 Port 登录后保存在 `PortSessionStore` 里的会话。这是允许的服务依赖；登录界面本身属于 Port。
- Gate → Gate Hub（`lib/services/gate_hub_client.dart`）：麦克风仲裁、服务登记、目录。
- Port → Rust 核心 TOTP 仓库、Port 后端会话。
- Setting → 本地 `SettingsStore`；只通过回调跳转到 Gate 的声音锁区块，不直接操作锁。
- 各页 → Control 的钥匙状态只读展示（例如 Gate 的操作授权说明）。

## 唯一的例外：锁屏上的内嵌 Port 登录

锁定时无法切换到 Port 标签。如果此时没有 Port 会话，Windows 无法识别口令，声纹也无法核对，用户会被卡住。
因此锁屏（`GateVoiceLockHost`）在没有 Port 会话时保留一个最小化的内嵌 `PortSessionLoginPanel`。
这是唯一允许在 Port 页以外出现 Port 登录界面的地方；登录本身不会开锁。

## 其他说明

- `/port-app/` 部署原来直接打开 Port 标签（当时 Port 页就是麦克风和 MCP 页面）。现在这些内容在 Gate，
  所以 `/port-app/` 改为直接打开 Gate 标签。
- 麦克风 / 服务相关控件的 `ValueKey` 仍以 `port-` 开头（例如 `port-mic-strip`），只是内部标识，界面文字不变。
- 独立路由 `/gate`（`GatePage`，从首页进入的 Agent Gate / Challenge 页）不在四个标签内，本次未改，
  它仍显示 Rust 核心的 agent 列表。
