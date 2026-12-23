import 'package:material_ui/material_ui.dart';

import '../bridge/generated/gate.dart';
import '../bridge/generated/key_state.dart' as rust;
import '../design/soundtitle_tokens.dart';

class GatePage extends StatelessWidget {
  const GatePage({
    super.key,
    this.isGreen = false,
    this.keyState,
    this.readiness,
  });

  final bool isGreen;
  final rust.KeyState? keyState;
  final GateReadiness? readiness;

  bool get _green =>
      keyState == rust.KeyState.greenActive || (keyState == null && isGreen);

  String get _keyLabel {
    switch (keyState) {
      case rust.KeyState.greenActive:
        return '绿钥匙 · 可申请 Gate';
      case rust.KeyState.redDayOne:
        return '红钥匙 · 限低风险 denoise';
      case rust.KeyState.suspended:
        return '已暂停 · 授权关闭';
      case rust.KeyState.revoked:
        return '已吊销 · 只读';
      case rust.KeyState.unregistered:
        return '未登记';
      case null:
        return isGreen ? '绿钥匙策略就绪' : '当前为红钥匙';
    }
  }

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
                  _green ? Icons.shield_outlined : Icons.lock_outline,
                  size: 40,
                  color: _green ? StColors.greenKey : StColors.redKey,
                ),
                const SizedBox(height: StSpace.md),
                Text(_keyLabel, style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  _green
                      ? '绿钥匙可申请一次性 Challenge；验证仍需要可信声纹、语义密码和匹配的音频会话。'
                      : '红钥匙仅允许低风险 denoise；其他操作需要升级为绿钥匙。',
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
                  subtitle: Text('可信声纹采集与设备密钥安全存储尚未接通。'),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.list_alt_outlined),
                  title: const Text('查看只读 readiness'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () =>
                      Navigator.of(context).pushNamed('/gate-readiness'),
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
        const SizedBox(height: StSpace.md),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('通道状态', style: StType.label),
                SizedBox(height: StSpace.sm),
                _TransportRow(
                  icon: Icons.hub_outlined,
                  name: 'MCP',
                  status: '未接入',
                ),
                _TransportRow(
                  icon: Icons.link_outlined,
                  name: '本地 IPC',
                  status: '未接入',
                ),
                _TransportRow(
                  icon: Icons.webhook_outlined,
                  name: 'REST Webhook',
                  status: '未接入',
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('当前 Challenge', style: StType.label),
                const SizedBox(height: StSpace.sm),
                Text(
                  readiness == null
                      ? '暂无。等待 Agent 发起 GateChallengeRequest。'
                      : readiness!.activeChallenges == 0
                      ? '暂无待验证 Challenge。'
                      : '有 ${readiness!.activeChallenges} 个待验证 Challenge。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.sm),
                Text(
                  '一次性 · 30 秒 · 需要匹配 audio_session_id',
                  style: StType.caption.copyWith(
                    color: StColors.mutedForeground,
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

class _TransportRow extends StatelessWidget {
  const _TransportRow({
    required this.icon,
    required this.name,
    required this.status,
  });

  final IconData icon;
  final String name;
  final String status;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
    child: Row(
      children: [
        Icon(icon, size: 18, color: StColors.mutedForeground),
        const SizedBox(width: StSpace.sm),
        Expanded(child: Text(name, style: StType.body)),
        Text(status, style: StType.caption.copyWith(color: StColors.warning)),
      ],
    ),
  );
}
