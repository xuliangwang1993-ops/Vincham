import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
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
        const Card(
          child: ListTile(
            leading: Icon(Icons.verified_user_outlined, color: StColors.accent),
            title: Text('SHA-256 审计链'),
            subtitle: Text('状态查看可用；持久化受保护锚点仍待接线。'),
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
      ],
    ),
  );
}
