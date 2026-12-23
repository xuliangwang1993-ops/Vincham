import 'package:material_ui/material_ui.dart';

import '../components/st_key_badge.dart';
import '../components/st_meter.dart';
import '../design/soundtitle_tokens.dart';

class SoundTitleHomePage extends StatelessWidget {
  const SoundTitleHomePage({
    super.key,
    required this.isGreen,
    required this.round,
  });
  final bool isGreen;
  final int round;

  @override
  Widget build(BuildContext context) {
    final tone = isGreen ? StColors.greenKey : StColors.redKey;
    final soft = isGreen ? StColors.greenKeySoft : StColors.redKeySoft;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('SoundTitle', style: StType.title),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: () {},
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(StSpace.lg),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text('声纹语义锁', style: StType.display)),
                StKeyBadge(
                  color: isGreen ? KeyColorView.green : KeyColorView.red,
                  label: isGreen ? '绿钥匙' : '红钥匙',
                ),
              ],
            ),
            const SizedBox(height: StSpace.xl),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: soft,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            isGreen
                                ? Icons.lock_open_rounded
                                : Icons.lock_outline_rounded,
                            color: tone,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: StSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isGreen ? 'Gate 已就绪' : '首日保护已启用',
                                style: StType.title,
                              ),
                              const SizedBox(height: StSpace.xs),
                              Text(
                                isGreen
                                    ? '高风险 Agent 操作需要声纹与语义联合核验'
                                    : '完成 5 轮功能植入式引导，升级为绿钥匙',
                                style: StType.body.copyWith(
                                  color: StColors.mutedForeground,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: StSpace.lg),
                    StMeter(
                      value: isGreen ? 1 : round / 5,
                      label: isGreen ? '注册完成' : '注册进度 $round / 5',
                      color: tone,
                    ),
                    const SizedBox(height: StSpace.lg),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: () {},
                        icon: Icon(
                          isGreen
                              ? Icons.shield_rounded
                              : Icons.arrow_forward_rounded,
                        ),
                        label: Text(isGreen ? '测试 Gate' : '继续注册'),
                        style: FilledButton.styleFrom(
                          backgroundColor: tone,
                          foregroundColor: StColors.foreground,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(StRadius.md),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: StSpace.md),
            Row(
              children: [
                Expanded(
                  child: _MetricCard(
                    icon: Icons.mic_none_rounded,
                    value: '监听关闭',
                    label: '麦克风状态',
                  ),
                ),
                const SizedBox(width: StSpace.md),
                Expanded(
                  child: _MetricCard(
                    icon: Icons.cloud_done_rounded,
                    value: '已同步',
                    label: '录音队列',
                  ),
                ),
              ],
            ),
            const SizedBox(height: StSpace.md),
            const Card(
              child: ListTile(
                contentPadding: EdgeInsets.all(StSpace.md),
                leading: Icon(
                  Icons.verified_user_outlined,
                  color: StColors.accent,
                ),
                title: Text('审计链完整', style: StType.label),
                subtitle: Text('最近验证：刚刚 · SHA-256 链无断点', style: StType.caption),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.icon,
    required this.value,
    required this.label,
  });
  final IconData icon;
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(StSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: StColors.mutedForeground),
          const SizedBox(height: StSpace.md),
          Text(value, style: StType.label),
          const SizedBox(height: StSpace.xs),
          Text(
            label,
            style: StType.caption.copyWith(color: StColors.mutedForeground),
          ),
        ],
      ),
    ),
  );
}
