import 'package:material_ui/material_ui.dart';

import '../components/field_monitor_card.dart';
import '../design/soundtitle_tokens.dart';
import '../services/field_monitor_service.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, this.fieldMonitorService});

  final FieldMonitorService? fieldMonitorService;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('设置', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('隐私与系统', style: StType.display),
        const SizedBox(height: StSpace.lg),
        const Card(
          child: ListTile(
            leading: Icon(Icons.mic_none_rounded),
            title: Text('麦克风权限'),
            subtitle: Text('按需申请；拒绝后可到系统设置调整。'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        const Card(
          child: ListTile(
            leading: Icon(Icons.key_rounded),
            title: Text('语义密码'),
            subtitle: Text('修改功能等待可信系统验证接通。'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: ListTile(
            leading: const Icon(Icons.pin_outlined, color: StColors.accent),
            title: const Text('验证码'),
            subtitle: const Text('加密保存的 TOTP 账号与逐位读码'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pushNamed('/totp'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: ListTile(
            leading: const Icon(
              Icons.verified_user_outlined,
              color: StColors.accent,
            ),
            title: const Text('TOTP 策略'),
            subtitle: const Text('只读状态，不授权；查看仓库是否打开、钥匙要求与生产授权开关。'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pushNamed('/totp-policy'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: ListTile(
            leading: const Icon(
              Icons.verified_user_outlined,
              color: StColors.accent,
            ),
            title: const Text('SHA-256 审计链'),
            subtitle: const Text('只读查看审计明细与 SHA-256 哈希链。'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pushNamed('/audit'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        const Card(
          key: ValueKey('key-backup-info'),
          child: ListTile(
            leading: Icon(Icons.shield_outlined),
            title: Text('密钥与备份'),
            subtitle: Text(
              '当前无密钥备份或迁移能力；密钥仅存本机安全存储，换机需重新绑定 TOTP 账号。详见 docs/key-backup.md。',
            ),
            isThreeLine: true,
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: ListTile(
            leading: const Icon(
              Icons.account_circle_outlined,
              color: StColors.accent,
            ),
            title: const Text('SoundTitle 账号'),
            subtitle: const Text('用 SoundTitle 账号登录；登录后此设备身份使用账号 subject'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pushNamed('/account'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        const Card(
          child: ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('SoundTitle'),
            subtitle: Text('跨平台 Rust Core · Flutter · FRB 2.11.1'),
          ),
        ),
        const SizedBox(height: StSpace.xl),
        FieldMonitorEntryTile(service: fieldMonitorService),
        const SizedBox(height: StSpace.xl),
        Text('隐私', style: StType.title),
        const SizedBox(height: StSpace.sm),
        Text(
          '声纹模板加密存储，原始注册音频不保存；审计只存 hash；'
          'TOTP 密钥用系统安全存储加密；生产授权未开放。',
          style: StType.body.copyWith(color: StColors.mutedForeground),
        ),
      ],
    ),
  );
}
