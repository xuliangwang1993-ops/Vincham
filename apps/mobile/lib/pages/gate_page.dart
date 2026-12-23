import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

class GatePage extends StatelessWidget {
  const GatePage({super.key, required this.isGreen});
  final bool isGreen;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Agent Gate', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('操作授权', style: StType.display),
        const SizedBox(height: StSpace.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  isGreen ? Icons.shield_outlined : Icons.lock_outline,
                  size: 40,
                  color: isGreen ? StColors.greenKey : StColors.redKey,
                ),
                const SizedBox(height: StSpace.md),
                Text(isGreen ? '绿钥匙策略就绪' : '当前为红钥匙', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  '高风险操作必须通过一次性 Challenge、语义密码与真实声纹联合验证。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.md),
                const Divider(color: StColors.divider),
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.warning_amber_rounded,
                    color: StColors.warning,
                  ),
                  title: Text('生产授权入口关闭'),
                  subtitle: Text('真实声纹采集与设备密钥安全存储尚未接通。'),
                ),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.lock),
                    label: const Text('等待可信验证桥接'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
