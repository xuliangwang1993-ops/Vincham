import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

class PostProcessPage extends StatelessWidget {
  const PostProcessPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('音频后期', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('后期处理', style: StType.display),
        const SizedBox(height: StSpace.lg),
        const Card(
          child: ListTile(
            leading: Icon(Icons.link_off_rounded, color: StColors.warning),
            title: Text('RX / True Spectral 未接线；不发送任务'),
            subtitle: Text('后端只读状态未接入；不展示任何处理结果。'),
          ),
        ),
        const SizedBox(height: StSpace.lg),
        const _ProviderTile(
          icon: Icons.graphic_eq_rounded,
          title: 'RX 降噪',
          subtitle: 'denoise · Worker 接口合同已定义，尚未接线',
        ),
        const SizedBox(height: StSpace.md),
        const _ProviderTile(
          icon: Icons.record_voice_over_rounded,
          title: 'RX 人声分离',
          subtitle: 'voice_isolation · Worker 接口合同已定义，尚未接线',
        ),
        const SizedBox(height: StSpace.md),
        const _ProviderTile(
          icon: Icons.multitrack_audio_rounded,
          title: 'True Spectral',
          subtitle: 'v1 异步任务、HMAC 回调与 SQLite 状态存储（合同已定义）',
        ),
        const SizedBox(height: StSpace.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Text(
              '实际 RX CLI 与 True Spectral 服务凭据尚未接线；当前不发送任务、不伪造处理结果。',
              style: StType.body.copyWith(color: StColors.mutedForeground),
            ),
          ),
        ),
      ],
    ),
  );
}

class _ProviderTile extends StatelessWidget {
  const _ProviderTile({
    required this.icon,
    required this.title,
    required this.subtitle,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: Icon(icon, color: StColors.accent),
      title: Text(title, style: StType.label),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.lock_outline, color: StColors.mutedForeground),
    ),
  );
}
