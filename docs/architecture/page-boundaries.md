# Vincham 四页验收规格（Control / Gate / Port / Setting）

适用范围：`apps/mobile`（Flutter，四个底部标签页）。按用户确认的四页验收规格实现，
不再沿用 8be3ebc 的扩展版设计。

## 一览

| 标签 | 只做 | 不做 |
| --- | --- | --- |
| Control | SoundTitle 登录入口、登录状态、声纹状态、Gate MCP 桥接（下拉框 + 连接 + 语音开关）、链路状态 | 暂停/吊销钥匙、采样条数、活体得分、刷脸入口、声音锁设置 |
| Gate | MCP 下拉框（可连接 MCP / 自定义 MCP / 其他可控麦可跳转设备）+ 连接 + 语音开关；只读：麦克风持有者、语音状态、链路状态、信息传输状态、在线设备 | 声音锁表单、服务搜索、手动抢麦/收回麦克风按钮 |
| Port | 授权下拉框 + 授权按钮；授权后自动抓取浏览器认证器二次认证信息、苹果短信自动弹出并显示、自动弹键盘、自动开麦拾音、读出内容显示并与二次认证信息比对、合格自动跳转；失败停在 Port 并写明具体原因 | TOTP 账号列表、统一 2FA 核验、导入/OCR、Port 登录、Key Safe |
| Setting | 语义密码录入、麦克风语义录入 + 听音测试、锁范围（当前设备/桌面/远程）、客户已有设备列表（只读） | 声纹/活体阈值滑块、Gate 声音锁入口 |

## 全局规则

- **未登录只读**：`VinChamShell` 通过 `accountLoader` 读取 `AccountIdentity`；未登录时
  Control / Gate / Setting 中需要登录的操作全部禁用，并显示「未登录：只读」。
- **状态文案统一**：未接通 / 未上报 / 未配置 / 未登录 / 失败原因。
- **语音成功即入声纹库**：`lib/voiceprint/voiceprint_sample_library.dart`。
  语义密码语音录入、麦克风语义录入、听音测试通过、Gate 语音指令执行成功时，
  调用 `VoiceprintSampleLibrary.store` 写入声纹库，带来源标注
  （`semantic_password` / `mic_semantic` / `listening_test` / `voice_command`），
  按内容哈希去重（`DedupingVoiceprintSampleLibrary`）。失败不入库。
  默认写入端点为 Port 后端 `POST /api/voiceprint/samples`（multipart：audio、transcript、source）；
  端点缺失时返回「声纹库写入接口尚未提供（HTTP 404）」，不伪造成功。

## 仍缺后端的能力（UI 只留只读占位与明确错误原因）

1. 浏览器认证器二次认证信息抓取（Port 授权后自动抓取）：`PortPage.authFetcher` 未注入时
   显示「浏览器认证器抓取能力尚未接入后端」。
2. 苹果短信自动弹出/读取：UI 有短信内容只读区域，短信来源尚未接入。
3. 声纹库写入接口 `POST /api/voiceprint/samples`：Port 后端未提供时返回 404 明确原因。
4. 自研传输服务（overlay）信息传输状态与在线设备：依赖原生 `vincham/overlay`
   `overlayProfiles`；通道不可用/未配置时显示具体原因。
5. 锁范围（当前设备/桌面/远程）：仅本地设置持久化（`VoiceSettings.lockScope`），
   尚未下发到原生锁实现。
6. 语义密码保存：走 `StBridge.updateSemanticPassword`（核心 FFI）。
