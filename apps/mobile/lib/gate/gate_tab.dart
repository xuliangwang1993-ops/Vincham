import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../overlay/overlay_channel.dart';
import '../overlay/overlay_channel_client.dart';
import '../overlay/overlay_profile_store.dart';
import '../gate_lock/voice_lock_speech.dart';
import '../port/mic_occupancy.dart';
import '../services/gate_hub_client.dart';
import '../voiceprint/voiceprint_sample_library.dart';
import 'mcp_bridge.dart';

/// Gate tab (accepted four-page spec).
///
/// Only: MCP dropdown (可连接 MCP / 自定义 MCP / 其他可控麦可跳转设备) + 连接
/// button + 语音开关, plus read-only 信息传输状态 / 在线设备 and read-only
/// 麦克风持有者 / 语音状态 / 链路状态. 抢麦、跳转全部由语音控制；没有手动
/// 抢麦 / 收回麦克风 / 服务搜索 / 声音锁表单按钮。
class GateTab extends StatefulWidget {
  const GateTab({
    super.key,
    this.hub,
    this.micProvider,
    this.pollInterval = const Duration(seconds: 4),
    this.listen,
    this.speech,
    this.voiceprintLibrary,
    this.enabled = true,
    this.overlayChannel,
    this.profileStore,
  });

  final GateHubClient? hub;
  final MicOccupancyProvider? micProvider;
  final Duration pollInterval;
  final Future<String?> Function()? listen;
  final VoiceLockSpeech? speech;
  final VoiceprintSampleLibrary? voiceprintLibrary;

  /// False when not logged in: controls disabled, page read-only.
  final bool enabled;
  final OverlayChannel? overlayChannel;
  final OverlayProfileStore? profileStore;

  @override
  State<GateTab> createState() => _GateTabState();
}

class _GateTabState extends State<GateTab> {
  late final GateHubClient _hub = widget.hub ?? GateHubClient();
  late final MicOccupancyProvider _mic =
      widget.micProvider ?? createMicOccupancyProvider(_hub);
  late final OverlayChannel _channel =
      widget.overlayChannel ?? MethodChannelOverlay();
  late final OverlayProfileStore _store =
      widget.profileStore ?? const FileOverlayProfileStore();

  Timer? _timer;
  MicOccupancySnapshot? _micSnap;
  String? _micError;
  OverlayChannelResult? _link;
  List<OverlayDeviceSummary>? _devices;
  String? _linkError;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
    if (widget.pollInterval > Duration.zero) {
      _timer = Timer.periodic(
        widget.pollInterval,
        (_) => _refresh(silent: true),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final snap = await _mic.snapshot();
      if (!mounted) return;
      setState(() {
        _micSnap = snap;
        _micError = null;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _micError = e is GateHubException ? e.message : '无法连接 Gate Hub：$e';
      });
    }
    await _refreshLink();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _refreshLink() async {
    final profile = await _store.read();
    if (!mounted) return;
    if (profile == null) {
      setState(() {
        _link = null;
        _devices = null;
        _linkError = '未配置传输服务 profile（${_store.description}）';
      });
      return;
    }
    final result = await _channel.overlayProfiles(profile.profileId);
    if (!mounted) return;
    setState(() {
      _link = result;
      if (!result.channelAvailable) {
        _linkError = '传输服务通道不可用：${result.message}';
      } else if (result.state == OverlayConnectionState.error) {
        _linkError = result.message.isEmpty
            ? '传输服务状态读取失败（${result.code}）'
            : result.message;
      } else {
        _linkError = null;
      }
      if (result.devices != null) _devices = result.devices;
    });
  }

  String _micHolderText() {
    final snap = _micSnap;
    if (snap == null) {
      return _micError != null ? '未接通（$_micError）' : (_loading ? '查询中…' : '未上报');
    }
    return snap.holderName.isEmpty ? '未上报' : snap.holderName;
  }

  String _voiceStateText() {
    final snap = _micSnap;
    if (snap == null) {
      return _micError != null ? '未接通（$_micError）' : '未上报';
    }
    final using = snap.occupants.where((o) => o.usingMicNow).toList();
    if (using.isNotEmpty) {
      return '正在使用：${using.map((o) => o.name).join('、')}';
    }
    return '空闲';
  }

  String _linkStateText() {
    if (_linkError != null) return _linkError!;
    final l = _link;
    if (l == null) return '未配置';
    if (l.state == OverlayConnectionState.error && l.message.isNotEmpty) {
      return '${l.state.label}：${l.message}';
    }
    return l.state.label;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final devices = _devices ?? const <OverlayDeviceSummary>[];
    final online = devices.where((d) => d.online == true && !d.revoked).length;
    return ListView(
      key: const ValueKey('gate-tab'),
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        const Text('Gate', style: StType.display),
        const SizedBox(height: StSpace.sm),
        const Text('MCP 连接 · 语音控制麦克风 · 信息传输状态', style: StType.caption),
        const SizedBox(height: StSpace.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: McpBridgeControls(
              hub: widget.hub,
              micProvider: widget.micProvider,
              listen: widget.listen,
              speech: widget.speech,
              voiceprintLibrary: widget.voiceprintLibrary,
              enabled: widget.enabled,
              onChanged: () => _refresh(silent: true),
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('gate-status-card'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('只读状态', style: StType.title),
                const SizedBox(height: StSpace.sm),
                _ReadRow(
                  label: '麦克风持有者',
                  value: _micHolderText(),
                  valueKey: const ValueKey('gate-mic-holder'),
                ),
                _ReadRow(
                  label: '语音状态',
                  value: _voiceStateText(),
                  valueKey: const ValueKey('gate-voice-state'),
                ),
                _ReadRow(
                  label: '链路状态',
                  value: _linkStateText(),
                  valueKey: const ValueKey('gate-link-state'),
                ),
                const SizedBox(height: StSpace.xs),
                Text(
                  '抢麦、跳转等操作全部由语音控制。${_mic.limitationNote}',
                  style: StType.caption,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('gate-transport-card'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('信息传输状态', style: StType.title),
                    const Spacer(),
                    if (_devices != null)
                      Text('在线 $online / ${devices.length}', style: StType.caption),
                  ],
                ),
                const SizedBox(height: StSpace.xs),
                Text(
                  '自研传输服务：${_linkStateText()}',
                  key: const ValueKey('gate-transport-state'),
                  style: StType.body.copyWith(
                    color: _linkError != null ? scheme.error : null,
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                const Text('在线设备', style: StType.label),
                const SizedBox(height: StSpace.xs),
                if (_devices == null)
                  Text(
                    _linkError ?? '设备列表尚未上报',
                    key: const ValueKey('gate-devices-empty'),
                    style: StType.caption,
                  )
                else if (devices.isEmpty)
                  Text(
                    '暂无可显示的设备',
                    key: const ValueKey('gate-devices-empty'),
                    style: StType.caption,
                  )
                else
                  for (final d in devices)
                    ListTile(
                      key: ValueKey('gate-device-${d.deviceId}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: const Icon(Icons.devices_rounded, size: 20),
                      title: Text(d.label, style: StType.body),
                      subtitle: Text(
                        'IP ${d.ipText}${d.online == null ? '' : (d.online! ? ' · 在线' : ' · 离线')}'
                        '${d.revoked ? ' · 已撤销' : ''}',
                        style: StType.caption,
                      ),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ReadRow extends StatelessWidget {
  const _ReadRow({required this.label, required this.value, this.valueKey});

  final String label;
  final String value;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 96, child: Text(label, style: StType.caption)),
          Expanded(
            child: Text(value, key: valueKey, style: StType.body),
          ),
        ],
      ),
    );
  }
}
