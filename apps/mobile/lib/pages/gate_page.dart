import 'package:material_ui/material_ui.dart';

import '../bridge/generated/error.dart';
import '../bridge/generated/gate.dart';
import '../bridge/generated/key_state.dart' as rust;
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';

class GatePage extends StatefulWidget {
  const GatePage({
    super.key,
    this.isGreen = false,
    this.keyState,
    this.readiness,
    this.issueChallenge,
  });

  final bool isGreen;
  final rust.KeyState? keyState;
  final GateReadiness? readiness;
  final Future<GateChallenge> Function(GateChallengeRequest)? issueChallenge;

  @override
  State<GatePage> createState() => _GatePageState();
}

class _GatePageState extends State<GatePage> {
  bool _requesting = false;
  String? _challengeMessage;
  String? _challengeError;

  bool get _challengeReady {
    final data = widget.readiness;
    return data != null && data.captureReady && data.transportReady;
  }

  String get _challengeReason {
    final data = widget.readiness;
    if (data == null) {
      return '未接入：可信采集桥未接通，无法申请 Challenge。';
    }
    if (!data.captureReady || !data.transportReady) {
      return '当前不可用：captureReady=${data.captureReady}，'
          'transportReady=${data.transportReady}；可信采集桥未接通。';
    }
    return 'Challenge 不授权，授权仍需一次性校验。';
  }

  Future<void> _requestChallenge() async {
    if (!_challengeReady || _requesting) return;
    setState(() {
      _requesting = true;
      _challengeMessage = null;
      _challengeError = null;
    });
    final request = GateChallengeRequest(
      protocolVersion: '1.0',
      agentId: 'soundtitle-mobile',
      operation: 'gate.challenge',
      riskLevel: 1,
      transport: AgentTransport.localIpc,
      nonce: 'mobile-local-challenge-request',
      issuedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    try {
      final challenge = widget.issueChallenge == null
          ? await StBridge.issueGateChallenge(request)
          : await widget.issueChallenge!(request);
      if (!mounted) return;
      setState(() {
        _challengeMessage =
            '收到 Challenge ${challenge.challengeId}；'
            'Challenge 不授权，授权仍需一次性校验。';
      });
    } on SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() => _challengeError = error.message);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _challengeError = '请求失败：$error');
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.keyState;
    final green =
        state == rust.KeyState.greenActive || (state == null && widget.isGreen);
    final data = widget.readiness;
    return Scaffold(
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
                    green ? Icons.shield_outlined : Icons.lock_outline,
                    size: 40,
                    color: green ? StColors.greenKey : StColors.redKey,
                  ),
                  const SizedBox(height: StSpace.md),
                  Text(_keyLabel, style: StType.title),
                  const SizedBox(height: StSpace.sm),
                  Text(
                    green
                        ? '绿钥匙可申请一次性 Challenge；验证仍需要可信声纹、语义密码和匹配的音频会话。'
                        : '红钥匙仅允许低风险 denoise；其他操作需要升级为绿钥匙。',
                    style: StType.body.copyWith(
                      color: StColors.mutedForeground,
                    ),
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
                    child: FilledButton.icon(
                      onPressed: _challengeReady && !_requesting
                          ? _requestChallenge
                          : null,
                      icon: const Icon(Icons.lock),
                      label: Text(
                        _challengeReady
                            ? _requesting
                                  ? '申请 Challenge 中'
                                  : '申请 Challenge'
                            : '申请 Challenge（当前不可用）',
                      ),
                    ),
                  ),
                  const SizedBox(height: StSpace.xs),
                  Text(
                    _challengeError ?? _challengeReason,
                    style: StType.caption.copyWith(
                      color: _challengeError != null
                          ? StColors.redKey
                          : StColors.warning,
                    ),
                  ),
                  if (_challengeMessage != null) ...[
                    const SizedBox(height: StSpace.xs),
                    Text(
                      _challengeMessage!,
                      style: StType.caption.copyWith(
                        color: StColors.mutedForeground,
                      ),
                    ),
                  ],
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
                  Row(
                    children: [
                      const Icon(Icons.shield_outlined, color: StColors.accent),
                      const SizedBox(width: StSpace.sm),
                      const Expanded(
                        child: Text('最新只读 readiness', style: StType.label),
                      ),
                      Text(
                        data == null ? '未接入' : '已读取',
                        style: StType.caption.copyWith(
                          color: data == null
                              ? StColors.warning
                              : StColors.accent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: StSpace.sm),
                  const Divider(color: StColors.divider),
                  _ReadyRow(label: 'MCP / IPC 通道', value: data?.transportReady),
                  _ReadyRow(label: '可信音频采集', value: data?.captureReady),
                  _ReadyRow(
                    label: '待验证 Challenge',
                    value: data?.activeChallenges,
                  ),
                  _ReadyRow(label: '活动 Token', value: data?.activeTokens),
                  const SizedBox(height: StSpace.sm),
                  Text(
                    'Challenge 不授权，授权仍需一次性校验',
                    style: StType.caption.copyWith(
                      color: StColors.mutedForeground,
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
                    data == null
                        ? '暂无。等待 Agent 发起 GateChallengeRequest。'
                        : data.activeChallenges == 0
                        ? '暂无待验证 Challenge。'
                        : '有 ${data.activeChallenges} 个待验证 Challenge。',
                    style: StType.body.copyWith(
                      color: StColors.mutedForeground,
                    ),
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

  String get _keyLabel {
    switch (widget.keyState) {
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
        return widget.isGreen ? '绿钥匙策略就绪' : '当前为红钥匙';
    }
  }
}

class _ReadyRow extends StatelessWidget {
  const _ReadyRow({required this.label, required this.value});

  final String label;
  final Object? value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
    child: Row(
      children: [
        Expanded(child: Text(label, style: StType.body)),
        Text(
          value == null ? '未接入' : '$value',
          style: StType.mono.copyWith(
            color: value == null
                ? StColors.warning
                : value == true
                ? StColors.greenKey
                : StColors.mutedForeground,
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
