import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../gate_lock/voice_lock_speech.dart';
import '../platform/speech_listener.dart';
import '../port/mic_occupancy.dart';
import '../services/gate_hub_client.dart';
import '../voiceprint/voiceprint_sample_library.dart';

/// What the Gate MCP dropdown can target.
///
/// The dropdown has exactly three groups, matching the accepted page spec:
/// 「可连接 MCP」「自定义 MCP」「其他可控麦可跳转设备」.
enum McpTargetKind { connectableMcp, customMcp, otherMicDevice }

class McpTarget {
  const McpTarget({
    required this.kind,
    required this.value,
    required this.label,
    this.service,
  });

  final McpTargetKind kind;

  /// Dropdown value: `catalog:<id>`, `custom`, `mic:<id>`.
  final String value;
  final String label;
  final CatalogService? service;
}

const String kMcpCustomValue = 'custom';

/// Builds the three dropdown groups from the Gate Hub catalog and apps.
///
/// - 可连接 MCP: catalog entries of kind `mcp` that are not connected yet.
/// - 自定义 MCP: always present (name + address fields).
/// - 其他可控麦可跳转设备: mic-capable apps/services that are not connected
///   and are not MCP entries (so they are not listed twice).
List<McpTarget> buildMcpTargets(
  List<CatalogService> catalog,
  List<HubApp> apps,
) {
  final targets = <McpTarget>[];
  final seen = <String>{};
  for (final s in catalog) {
    if (s.connected) continue;
    if (s.kind == 'mcp') {
      targets.add(
        McpTarget(
          kind: McpTargetKind.connectableMcp,
          value: 'catalog:${s.id}',
          label: '可连接 MCP · ${s.name}',
          service: s,
        ),
      );
      seen.add(s.id);
    }
  }
  targets.add(
    const McpTarget(
      kind: McpTargetKind.customMcp,
      value: kMcpCustomValue,
      label: '自定义 MCP…',
    ),
  );
  for (final a in apps) {
    if (!a.micCapable || a.status != 'connected') continue;
    if (seen.contains(a.id)) continue;
    targets.add(
      McpTarget(
        kind: McpTargetKind.otherMicDevice,
        value: 'mic:${a.id}',
        label: '其他可控麦可跳转设备 · ${a.name.isEmpty ? a.id : a.name}',
      ),
    );
  }
  for (final s in catalog) {
    if (s.connected || !s.micCapable || s.kind == 'mcp') continue;
    if (seen.contains(s.id)) continue;
    targets.add(
      McpTarget(
        kind: McpTargetKind.otherMicDevice,
        value: 'mic:${s.id}',
        label: '其他可控麦可跳转设备 · ${s.name}',
        service: s,
      ),
    );
  }
  return targets;
}

/// MCP bridge controls: target dropdown + 连接 button + 语音开关.
///
/// Used on Control (Gate MCP 桥接) and on Gate. All other operations
/// (抢麦 / 跳转) are driven by voice through [listen] → `/api/voice/resolve`;
/// there are no manual hand-over, reclaim or service-search buttons.
class McpBridgeControls extends StatefulWidget {
  const McpBridgeControls({
    super.key,
    this.hub,
    this.micProvider,
    this.listen,
    this.speech,
    this.voiceprintLibrary,
    this.enabled = true,
    this.onNotice,
    this.onChanged,
  });

  final GateHubClient? hub;
  final MicOccupancyProvider? micProvider;
  final Future<String?> Function()? listen;

  /// Speech capture with audio bytes; when set it is used instead of [listen]
  /// so a successful voice command can be stored in the voiceprint library.
  final VoiceLockSpeech? speech;
  final VoiceprintSampleLibrary? voiceprintLibrary;

  /// False when not logged in: controls are disabled (read-only).
  final bool enabled;
  final ValueChanged<String?>? onNotice;
  final VoidCallback? onChanged;

  @override
  State<McpBridgeControls> createState() => McpBridgeControlsState();
}

class McpBridgeControlsState extends State<McpBridgeControls> {
  late final GateHubClient _hub = widget.hub ?? GateHubClient();
  late final MicOccupancyProvider _mic =
      widget.micProvider ?? createMicOccupancyProvider(_hub);

  List<McpTarget> _targets = const [];
  String? _selected;
  bool _loading = true;
  bool _busy = false;
  bool _listening = false;
  String? _error;
  String? _notice;
  final _customName = TextEditingController();
  final _customUrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    _customName.dispose();
    _customUrl.dispose();
    super.dispose();
  }

  void _setNotice(String? text) {
    if (!mounted) return;
    setState(() => _notice = text);
    widget.onNotice?.call(text);
  }

  Future<void> refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final results = await Future.wait<Object>([
        _hub.fetchApps(),
        _hub.fetchCatalog(),
      ]);
      if (!mounted) return;
      final targets = buildMcpTargets(
        results[1] as List<CatalogService>,
        results[0] as List<HubApp>,
      );
      setState(() {
        _targets = targets;
        _loading = false;
        _error = null;
        if (_selected != null && !targets.any((t) => t.value == _selected)) {
          _selected = null;
        }
      });
      widget.onChanged?.call();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is GateHubException ? e.message : '无法连接 Gate Hub：$e';
        _loading = false;
      });
    }
  }

  McpTarget? get _selectedTarget {
    final v = _selected;
    if (v == null) return null;
    for (final t in _targets) {
      if (t.value == v) return t;
    }
    return null;
  }

  Future<void> _connect() async {
    final target = _selectedTarget;
    if (target == null) {
      _setNotice('请先选择要连接的 MCP');
      return;
    }
    if (_busy) return;
    if (target.kind == McpTargetKind.customMcp) {
      final name = _customName.text.trim();
      final url = _customUrl.text.trim();
      if (name.isEmpty || url.isEmpty) {
        _setNotice('请填写自定义 MCP 的名称和地址');
        return;
      }
      setState(() => _busy = true);
      try {
        final r = await _hub.connect({
          'name': name,
          'url': url,
          'mic_capable': false,
        });
        final ok = r.ok && r.status != 'failed';
        _setNotice(
          ok
              ? '$name 已登记并连接'
              : '$name 连接失败${r.message.isEmpty ? '' : '：${r.message}'}',
        );
      } on Object catch (e) {
        _setNotice('$name 连接失败：$e');
      }
      if (mounted) setState(() => _busy = false);
      await refresh();
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await _hub.connect({
        'catalog_id': target.service?.id ?? target.value.split(':').last,
      });
      final ok = r.ok && r.status != 'failed';
      final name = target.service?.name ?? target.label;
      _setNotice(
        ok
            ? '$name 已连接'
            : '$name 连接失败${r.message.isEmpty ? '' : '：${r.message}'}',
      );
    } on Object catch (e) {
      _setNotice('连接失败：$e');
    }
    if (mounted) setState(() => _busy = false);
    await refresh();
  }

  Future<void> _voiceSwitch() async {
    if (_listening) return;
    final listen = widget.listen;
    final speech = widget.speech;
    final canSpeak =
        speech != null || listen != null || speechRecognitionSupported;
    String? text;
    SpokenAttempt? attempt;
    if (canSpeak) {
      setState(() {
        _listening = true;
        _notice = '请说出指令，例如“把麦给 True Spectral”';
      });
      try {
        if (speech != null) {
          attempt = await speech.capture();
          if (attempt.sttAvailable) text = attempt.transcript;
        } else {
          text = await (listen ?? listenOnce)();
        }
      } on Object {
        text = null;
      }
      if (!mounted) return;
      setState(() => _listening = false);
    }
    if (text == null || text.trim().isEmpty) {
      text = await _askCommand(speechTried: canSpeak);
    }
    if (text == null || text.trim().isEmpty) return;
    final cmd = text.trim();
    setState(() => _busy = true);
    MicActionOutcome outcome;
    try {
      outcome = await _mic.voiceCommand(cmd);
    } on Object catch (e) {
      outcome = MicActionOutcome(ok: false, message: '$e');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    var notice = outcome.message.isEmpty
        ? (outcome.ok ? '已完成' : '操作失败')
        : outcome.message;
    // A successful voice command is stored in the voiceprint library.
    if (outcome.ok) {
      final library = widget.voiceprintLibrary ?? voiceprintSampleLibrary;
      final stored = await library.store(
        wavBytes: attempt?.wavBytes,
        transcript: cmd,
        source: VoiceprintSampleSource.voiceCommand,
      );
      notice = '$notice；${stored.message}';
    }
    _setNotice(notice);
    await refresh();
  }

  Future<String?> _askCommand({required bool speechTried}) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('语音切换麦克风'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              speechTried
                  ? '没有识别到语音，可以直接输入指令。'
                  : '此平台暂未接入语音识别，请输入指令文本（等同语音转文字后的结果）。',
              style: StType.caption,
            ),
            const SizedBox(height: StSpace.sm),
            TextField(
              key: const ValueKey('port-voice-command-field'),
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '把麦给 True Spectral / 收回麦克风',
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('port-voice-command-submit'),
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('执行'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return null;
    final t = result.trim();
    // "收回麦克风" is not parsed by the hub resolver; map it to reclaim.
    if (RegExp(
      r'^(收回|拿回|回收)(麦克风|麦)|^take (the )?mic back$',
      caseSensitive: false,
    ).hasMatch(t)) {
      setState(() => _busy = true);
      MicActionOutcome outcome;
      try {
        outcome = await _mic.reclaimMic();
      } on Object catch (e) {
        outcome = MicActionOutcome(ok: false, message: '$e');
      }
      if (!mounted) return null;
      setState(() => _busy = false);
      _setNotice(
        outcome.message.isEmpty
            ? (outcome.ok ? '已完成' : '操作失败')
            : outcome.message,
      );
      await refresh();
      return null;
    }
    return t;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selectedTarget;
    final custom = selected?.kind == McpTargetKind.customMcp;
    final enabled = widget.enabled;
    return Column(
      key: const ValueKey('mcp-bridge-controls'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: StSpace.sm),
            child: Text(
              _error!,
              key: const ValueKey('port-error'),
              style: StType.caption.copyWith(color: scheme.error),
            ),
          ),
        DropdownButtonFormField<String>(
          key: const ValueKey('mcp-target-dropdown'),
          initialValue: _selected,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: '选择 MCP',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          hint: Text(
            _loading ? '加载可连接 MCP…' : '可连接 MCP / 自定义 MCP / 其他可控麦可跳转设备',
          ),
          items: [
            for (final t in _targets)
              DropdownMenuItem<String>(
                key: ValueKey('mcp-target-${t.value}'),
                value: t.value,
                child: Text(t.label, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: enabled && !_busy
              ? (v) => setState(() {
                  _selected = v;
                  _notice = null;
                })
              : null,
        ),
        if (custom) ...[
          const SizedBox(height: StSpace.sm),
          TextField(
            key: const ValueKey('mcp-custom-name'),
            controller: _customName,
            enabled: enabled && !_busy,
            decoration: const InputDecoration(labelText: '自定义 MCP 名称'),
          ),
          const SizedBox(height: StSpace.xs),
          TextField(
            key: const ValueKey('mcp-custom-url'),
            controller: _customUrl,
            enabled: enabled && !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'MCP 地址（https://…）'),
          ),
        ],
        const SizedBox(height: StSpace.sm),
        Wrap(
          spacing: StSpace.sm,
          runSpacing: StSpace.xs,
          children: [
            FilledButton(
              key: const ValueKey('mcp-connect-button'),
              onPressed: enabled && !_busy && !_loading ? _connect : null,
              child: Text(_busy ? '连接中…' : '连接'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('port-voice-switch'),
              onPressed: enabled && !_busy && !_listening ? _voiceSwitch : null,
              icon: Icon(
                _listening
                    ? Icons.graphic_eq
                    : Icons.record_voice_over_outlined,
                size: 18,
              ),
              label: Text(_listening ? '正在听…' : '语音开关'),
            ),
          ],
        ),
        if (!enabled)
          const Padding(
            padding: EdgeInsets.only(top: StSpace.xs),
            child: Text('未登录：只读，连接与语音开关已禁用。', style: StType.caption),
          ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(top: StSpace.xs),
            child: Text(
              _notice!,
              key: const ValueKey('port-notice'),
              style: StType.caption.copyWith(color: scheme.primary),
            ),
          ),
      ],
    );
  }
}
