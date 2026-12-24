# 密钥备份、迁移与恢复说明

> 当前版本**不提供**密钥导出、密钥备份文件、跨设备同步或自动迁移能力。
> 本文档说明现有存储边界、换机/备份风险以及推荐的重新绑定恢复流程。

## 当前密钥存放位置

SoundTitle 的 TOTP 仓库（`totp_vault`）使用随机生成的 32 字节 vault key，并通过
AES-256-GCM 加密账号密钥。该 vault key 只在运行时交给 Rust Core 使用，不写入
日志、审计事件或普通应用文件。

| 平台 | vault key 的保护与存放 |
| --- | --- |
| Android | `MainActivity.kt` 首次调用 `getOrCreateVaultKey` 时，在 Android Keystore 生成设备绑定的 AES-256 密钥（alias `soundtitle.totp.vault.key.v1`，当前不要求用户认证），用 AES-256-GCM 包裹随机 32 字节 vault key；仅把包裹后的密文 `IV:ciphertext`（Base64）存入应用私有 `SharedPreferences`：文件名 `soundtitle_secure_store`，key `totp_vault_key_v1`（`MODE_PRIVATE`）。明文 vault key 不落盘。若 Keystore 密钥或 SharedPreferences 密文只存在其一，会以 `vault key storage is incomplete` fail-closed，不会静默生成新密钥。 |
| iOS | `AppDelegate.swift` 在 Keychain 中以 generic password 保存随机 32 字节 vault key：service `com.soundtitle.soundtitle.vault`，account `totp-vault-key-v1`，可访问性为 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`。密钥不写入 `UserDefaults`、应用文件或日志。 |
| 运行时桥接 | `apps/mobile/lib/platform/secure_key_channel.dart` 只暴露 `getOrCreateVaultKey`，没有导出、备份或迁移方法。 |
| 加密仓库 | `core/soundtitle-core/src/totp_vault.rs` 使用该 vault key 以 AES-256-GCM 加密 TOTP 仓库。丢失或替换 vault key 后，已有仓库无法打开（`totp vault cannot be unlocked with this device key` / `totp vault is damaged`）。 |

## 备份与迁移风险

### 设备迁移 / 换机

- **Android**：Android Keystore 密钥不可导出且绑定设备。换机、卸载、清除应用数据、
  恢复出厂设置或 Keystore 被重置后，旧 Keystore 密钥不存在；即使旧设备的
  `SharedPreferences` 密文通过系统备份被复制到新设备，也无法解密，并会因
  密钥存储不完整而拒绝启动仓库。旧 TOTP 仓库因此不可恢复。
- **iOS**：`ThisDeviceOnly` 明确禁止 Keychain 项随 iCloud/iTunes 备份或设备迁移
  到新设备；设备抹除/重置后原 vault key 也会丢失。即使应用容器里的 TOTP 数据库
  通过备份恢复，缺少 vault key 仍无法打开仓库。
- 把旧设备上的 `SharedPreferences`、Keychain 项或 TOTP 数据库直接复制到另一台
  设备不能完成迁移；密文离开设备绑定密钥后没有恢复价值。

### iOS 备份排除

- 当前 Keychain 项使用 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不参与
  跨设备备份恢复和迁移。这是有意的安全边界，不能为了“方便换机”改成可同步或可
  备份的 Keychain 可访问性级别。
- iOS 系统备份可能包含应用容器内的加密 TOTP 数据库，但由于排除在备份外的
  Keychain vault key 不会随备份恢复，这份数据库不能当作可迁移备份使用。

### Android 备份与反备份

- Android Keystore 密钥本身不会进入 Auto Backup 或 `adb backup`，但当前
  `AndroidManifest.xml` 尚未声明 `android:allowBackup="false"`，也未配置
  `android:dataExtractionRules` / `android:fullBackupContent` 排除规则；系统
  默认备份仍可能复制 `SharedPreferences` 中的包裹密文、TOTP 数据库或审计数据库。
  这些副本既不是可用的密钥备份，恢复后还会因缺少设备绑定的 Keystore 密钥而失败。
- 后续若补充备份排除策略，应排除/禁止备份 vault 相关存储；不应通过还原密文或
  关闭 Keystore 绑定来制造可迁移密钥。

### 其他不可逆场景

- 设备丢失、损坏、恢复出厂设置或平台安全存储被清除后，当前没有密钥托管、恢复码
  或云端密钥副本，旧 TOTP 仓库无法解密。
- Root/越狱、系统备份提取或运行时调试可能暴露内存中的明文密钥；不要通过日志、
  截图、剪贴板或崩溃上报扩散密钥。

## 推荐的恢复流程

恢复的目标不是迁移旧 vault key，而是在新设备上建立新的本地 vault key，并让
TOTP 账号重新绑定到新设备。

### 新设备

1. 全新安装 SoundTitle 并让 Rust Core 初始化新的本地状态；不要复制旧设备的
   `SharedPreferences`、Keychain、应用数据库或整机应用备份。
2. 准备各 TOTP 账号的原始 `otpauth://` 配置或服务商提供的恢复码/备用验证方式。
   SoundTitle 本身不保存可导出的明文配置。
3. 在新设备的“验证码”/TOTP 页面逐个重新绑定或导入账号（对应
   `totpImportAccount`），并确认每个账号生成的验证码能被对应服务接受。
4. 在确认新设备可正常使用前，不要禁用服务商侧原有的其他验证方式；服务允许时，
   先添加新设备验证器，再删除旧验证器。

### 旧设备清空

1. 新设备验证成功后，在旧设备的 TOTP 页面逐个移除账号（对应
   `totpRemoveAccount`），或清除旧设备的整个应用数据。
2. 卸载 SoundTitle；若设备要转手、维修或报废，执行恢复出厂设置以销毁设备绑定的
   Keystore/Keychain 密钥及残留密文数据。
3. 若旧设备已丢失或无法操作，立即使用各服务的恢复码/客服流程重新绑定 TOTP，
   并撤销旧设备上的会话与不再使用的恢复码。

## 绝不做的操作

- **绝不导出明文 vault key**：不提供“显示密钥”“复制密钥”“导出二维码/密钥文件”
  等任何接口或按钮。
- **绝不跨设备同步或复制密钥**：不把 Android Keystore 包裹密文、iOS Keychain 项
  或 vault key 上传云端、写入备份文件、通过剪贴板/通知/分享传递，也不把旧密文当作
  可恢复备份。
- **绝不把密钥写入日志或审计**：vault key、Base64 原始密钥、Keystore 密文 blob、
  Keychain 原始数据和 TOTP 密钥不得出现在日志、审计事件、崩溃报告、调试输出或 UI。
- **绝不弱化平台保护**：不把 iOS Keychain 可访问性改成可备份/可同步级别，不使
  Android Keystore 密钥可导出或脱离设备绑定，不用软件明文密钥替代系统安全存储。
- **绝不在存储不完整时静默生成新密钥**：保留现有 fail-closed 行为，避免旧仓库被
  新密钥覆盖而误以为已完成恢复。
