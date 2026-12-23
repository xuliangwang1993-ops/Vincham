import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../components/st_meter.dart';

class EnrollPage extends StatelessWidget {
  const EnrollPage({super.key, required this.round});
  final int round;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('声纹注册', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('五轮功能引导', style: StType.display),
        const SizedBox(height: StSpace.sm),
        Text(
          '每轮都需要真实采集、语义核验与 Echo Gate 质量检查。',
          style: StType.body.copyWith(color: StColors.mutedForeground),
        ),
        const SizedBox(height: StSpace.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('第 $round / 5 轮', style: StType.title),
                const SizedBox(height: StSpace.md),
                StMeter(value: round / 5, label: '注册进度'),
                const SizedBox(height: StSpace.lg),
                const Icon(
                  Icons.mic_none_rounded,
                  size: 40,
                  color: StColors.mutedForeground,
                ),
                const SizedBox(height: StSpace.md),
                const Text('可信采集未接通', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  '系统不会把客户端提交的布尔值或模拟向量视为声纹证明。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.lg),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.lock_outline),
                    label: const Text('等待可信音频桥接'),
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
