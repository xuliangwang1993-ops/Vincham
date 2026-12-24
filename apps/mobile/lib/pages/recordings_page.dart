import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

class RecordingsPage extends StatelessWidget {
  const RecordingsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('录音与共享', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('录音队列', style: StType.display),
        const SizedBox(height: StSpace.sm),
        Text(
          '仅用户主动录音进入共享存储队列；声纹注册原始音频不会保存或上传。',
          style: StType.body.copyWith(color: StColors.mutedForeground),
        ),
        const SizedBox(height: StSpace.lg),
        const Card(
          child: ListTile(
            leading: Icon(Icons.cloud_off_outlined, color: StColors.warning),
            title: Text('队列未接入'),
            subtitle: Text('StorageAdapter 未接线，录音上传任务与队列状态暂不显示。'),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: ListTile(
            leading: const Icon(Icons.mic_none_rounded),
            title: const Text('开始主动录音'),
            subtitle: const Text('暂不可用：可信 Gate 一次性授权未接通。'),
            trailing: const Icon(Icons.lock_outline),
            onTap: null,
          ),
        ),
      ],
    ),
  );
}
