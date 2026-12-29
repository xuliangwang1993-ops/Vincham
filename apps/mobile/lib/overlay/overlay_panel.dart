import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../gate_lock/voice_lock_speech.dart';
import 'overlay_channel.dart';
import 'overlay_channel_client.dart';
import 'overlay_network_api.dart';
import 'overlay_profile_store.dart';
import 'overlay_voice.dart';

/// Vincham overlay network card shown inside the Gate bridge area.
///
/// - 「配置 Gate」calls `vincham/overlay` `provision(profileId)`: the native
///   host reads the trusted bootstrap / pinned trust anchor, registers the
///   device, obtains a session and imports the signed profile into Keychain.
///   Dart only passes the pre-provisioned `profileId` and receives `state`
///   plus `configured`; no token, device key, WireGuard key or session
///   credential ever crosses this UI.
/// - 「连接 / 断开」use the same channel's `connect(profileId)` /
///   `disconnect()`. A missing profile reference or an unavailable channel
///   never shows as connected.
/// - Devices / ACLs come from the no-session Gate calls `gate_network_status`
///   and `list_acls` only. `relay_state` is not read and `discover` is not
///   called without a real device session.
/// - Voice: the platform speech pipeline's transcript is parsed by
///   [parseOverlayVoiceIntent]; connect, disconnect, SSH and revoking an
///   authorization each show the recognised text in a confirmation dialog
///   before anything happens. Unsupported speech is reported explicitly.
class OverlayPanel extends StatefulWidget {
  const OverlayPanel({
    super.key,
    this.channel,
    this.api,
    this.profileStore,
    this.speech,
  });

  final OverlayChannel? channel;
  final OverlayNetworkApi? api;
  final OverlayProfileStore? profileStore;

  /// Speech-to-text capture. Defaults to the app's existing platform speech
  /// pipeline ([PlatformVoiceLockSpeech]: Web Speech API / Vosk / iOS speech).
  final VoiceLockSpeech? speech;

  @override
  State<OverlayPanel> createState() => _OverlayPanelState();
}

class _OverlayPanelState extends State<OverlayPanel> {
  late final OverlayChannel _channel = widget.channel ?? MethodChannelOverlay();
  late final OverlayNetworkApi _api = widget.api ?? OverlayNetworkApi();
  late final OverlayProfileStore _store =
      widget.profileStore ?? const FileOverlayProfileStore();
  late final VoiceLockSpeech _speech =
      widget.speech ?? const PlatformVoiceLockSpeech();

  OverlayProfileConfig? _profile;
  bool _profileLoaded = false;
  OverlayChannelResult? _conn;

  /// From `provision`: true only when native reports a valid stored profile.
  bool? _configured;
  OverlayNetworkSnapshot? _snapshot;
  String? _apiError;
  bool _apiAttempted = false;
  bool _busy = false;
  bool _listening = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final profile = await _store.read();
    if (!mounted) return;
    setState(() {
      _profile = profile;
      _profileLoaded = true;
    });
    // Without a profileId reference there is nothing this UI may pass to the
    // channel; do not query anything until the user refreshes.
    if (profile == null) return;
    await _refreshChannel();
    await _refreshNetwork();
  }

  Future<void> _refreshChannel() async {
    // Without a profile reference the channel cannot be used; never show a
    // stale "connected" from a previous profile.
    if (_profile == null) {
      if (!mounted) return;
      setState(() => _conn = null);
      return;
    }
    final result = await _channel.status();
    if (!mounted) return;
    setState(() => _conn = result);
  }

  Future<void> _refreshNetwork({bool force = false}) async {
    if (!force && _profile == null) return;
    _apiAttempted = true;
    try {
      final snap = await _api.load();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _apiError = null;
      });
    } on OverlayApiException catch (e) {
      if (!mounted) return;
      setState(() => _apiError = e.message);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _apiError = '$e');
    }
  }

  Future<void> _refreshAll() async {
    await _refreshChannel();
    await _refreshNetwork(force: true);
  }

  String _stateText() {
    if (!_profileLoaded) return '读取配置…';
    if (_profile == null) return '未配置（未连接）';
    final c = _conn;
    if (c == null) return '查询中…';
    if (!c.channelAvailable) {
      return '通道不可用（未连接）';
    }
    final base = c.state.label;
    if (c.state == OverlayConnectionState.error && c.message.isNotEmpty) {
      return '$base：${c.message}';
    }
    return base;
  }

  bool get _isConnected =>
      _profile != null && _configured != false && (_conn?.isConnected ?? false);

  String _configuredText() {
    if (_profile == null) return '配置状态：未配置';
    switch (_configured) {
      case true:
        return '配置状态：已配置（原生受信配置）';
      case false:
        return '配置状态：未配置';
      case null:
        return '配置状态：未确认（点「配置 Gate」向原生确认）';
    }
  }

  Future<void> _provision() async {
    final profile = _profile;
    if (profile == null) {
      setState(() => _notice = '缺少 Gate profileId 引用，无法配置');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _channel.provision(profile.profileId);
    if (!mounted) return;
    final configured = result.channelAvailable && result.configured == true;
    setState(() {
      _busy = false;
      _conn = result;
      _configured = configured;
      _notice = configured
          ? '原生配置已就绪（state：${result.state.label}）'
          : _provisionFailureText(result);
    });
    await _refreshNetwork();
  }

  String _provisionFailureText(OverlayChannelResult r) {
    if (!r.channelAvailable) return '通道不可用（未配置）：${r.message}';
    final detail = r.message.isNotEmpty ? r.message : r.code;
    return '未配置：${detail.isEmpty ? '原生未返回 configured' : detail}';
  }

  Future<void> _connect() async {
    final profile = _profile;
    if (profile == null) {
      setState(() => _notice = '缺少 overlay profile 配置，无法连接');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _channel.connect(profile.profileId);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _conn = result;
      if (result.code == 'profile_not_found' ||
          result.code == 'authorization_key_missing' ||
          result.code == 'bootstrap_missing') {
        _configured = false;
      }
      _notice = result.state == OverlayConnectionState.connected
          ? 'overlay 已连接'
          : (result.message.isNotEmpty
                ? result.message
                : 'overlay：${result.state.label}');
    });
    await _refreshNetwork();
  }

  Future<void> _disconnect() async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _channel.disconnect();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _conn = result;
      _notice = result.state == OverlayConnectionState.disconnected
          ? 'overlay 已断开'
          : (result.message.isNotEmpty
                ? result.message
                : 'overlay：${result.state.label}');
    });
  }

  // ------------------------------------------------------------- voice

  Future<bool> _confirm(
    String title,
    String body, {
    String? spoken,
    Key? yesKey,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (spoken != null && spoken.isNotEmpty) ...[
              Text('识别到：「$spoken」', style: StType.caption),
              const SizedBox(height: StSpace.xs),
            ],
            Text(body),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: yesKey ?? const ValueKey('overlay-confirm-yes'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _voice() async {
    if (_listening) return;
    setState(() {
      _listening = true;
      _notice = '正在听…';
    });
    SpokenAttempt attempt;
    try {
      attempt = await _speech.capture();
    } on Object catch (e) {
      attempt = SpokenAttempt(sttAvailable: false, message: '语音识别失败：$e');
    }
    if (!mounted) return;
    setState(() => _listening = false);
    if (!attempt.sttAvailable) {
      final reason = attempt.message.isEmpty ? '此平台暂未接入语音识别' : attempt.message;
      setState(() => _notice = reason);
      final text = await _askCommand(speechTried: true, reason: reason);
      if (text == null || text.trim().isEmpty) return;
      await _executeTranscript(text.trim());
      return;
    }
    final transcript = (attempt.transcript ?? '').trim();
    if (transcript.isEmpty) {
      final reason = attempt.message.isEmpty
          ? '没有识别到语音，可以直接输入指令'
          : '没有识别到语音：${attempt.message}';
      setState(() => _notice = reason);
      final text = await _askCommand(speechTried: true, reason: reason);
      if (text == null || text.trim().isEmpty) return;
      await _executeTranscript(text.trim());
      return;
    }
    await _executeTranscript(transcript);
  }

  Future<void> _executeTranscript(String transcript) async {
    final intent = parseOverlayVoiceIntent(transcript);
    await _handleIntent(intent, transcript);
  }

  Future<String?> _askCommand({
    required bool speechTried,
    required String reason,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _OverlayCommandDialog(reason: reason),
    );
  }

  Future<void> _handleIntent(OverlayVoiceIntent intent, String spoken) async {
    switch (intent.action) {
      case OverlayVoiceAction.unsupported:
        setState(() => _notice = '识别到「$spoken」：${intent.reason}');
      case OverlayVoiceAction.connect:
        await _voiceConnect(spoken);
      case OverlayVoiceAction.disconnect:
        await _voiceDisconnect(spoken);
      case OverlayVoiceAction.ssh:
        await _voiceSsh(intent.deviceQuery, spoken);
      case OverlayVoiceAction.revokeAuthorization:
        await _voiceRevoke(intent.deviceQuery, spoken);
    }
  }

  Future<void> _voiceConnect(String spoken) async {
    if (_profile == null) {
      setState(() => _notice = '缺少 overlay profile 配置，无法连接');
      return;
    }
    if (_configured == false) {
      setState(() => _notice = '设备网络未配置，请先点「配置 Gate」');
      return;
    }
    final go = await _confirm(
      '连接设备网络',
      '将通过 overlay 通道连接配置 ${_profile!.profileId}。确认连接？',
      spoken: spoken,
    );
    if (!go) return;
    await _connect();
  }

  Future<void> _voiceDisconnect(String spoken) async {
    final go = await _confirm(
      '断开设备网络',
      '将断开当前 overlay 连接。确认断开？',
      spoken: spoken,
    );
    if (!go) return;
    await _disconnect();
  }

  OverlayAuthorizedDevice? _matchDevice(String query) {
    final snap = _snapshot;
    if (snap == null) return null;
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    for (final d in snap.devices) {
      if (d.deviceId.toLowerCase() == q || d.label.toLowerCase() == q) {
        return d;
      }
    }
    for (final d in snap.devices) {
      if (d.deviceId.toLowerCase().contains(q) ||
          d.label.toLowerCase().contains(q)) {
        return d;
      }
    }
    return null;
  }

  Future<void> _voiceSsh(String query, String spoken) async {
    if (_snapshot == null) {
      setState(() => _notice = '设备列表尚未加载，无法 SSH');
      return;
    }
    final device = _matchDevice(query);
    if (device == null) {
      setState(() => _notice = '未找到已授权设备：$query（没有对应 ACL 授权）');
      return;
    }
    if (!device.allowsSsh) {
      setState(() => _notice = '设备 ${device.label} 未获得 SSH 授权（缺少 ACL）');
      return;
    }
    // list_acls carries no virtual IP / SSH port, and Dart has no real
    // device-session entry yet: report the recognised intent truthfully
    // instead of guessing an address.
    setState(
      () => _notice =
          '识别到「$spoken」：设备 ${device.label} 已授权 SSH，'
          '但虚拟 IP / 端口未上报（需要真实设备会话），未打开 SSH',
    );
  }

  Future<void> _voiceRevoke(String query, String spoken) async {
    if (_snapshot == null) {
      setState(() => _notice = '设备列表尚未加载，无法撤销授权');
      return;
    }
    final device = _matchDevice(query);
    if (device == null) {
      setState(() => _notice = '未找到已授权设备：$query（没有对应 ACL 授权）');
      return;
    }
    await _revokeDevice(device, fromVoice: true, spoken: spoken);
  }

  Future<void> _revokeDevice(
    OverlayAuthorizedDevice device, {
    bool fromVoice = false,
    String? spoken,
  }) async {
    if (device.aclIds.isEmpty) {
      setState(() => _notice = '设备 ${device.label} 没有可撤销的授权');
      return;
    }
    final go = await _confirm(
      '撤销对 ${device.label} 的授权',
      '将撤销 ${device.aclIds.length} 条 ACL 授权（${device.aclIds.join('、')}）。\n'
          '这是授权变更，确认后会立即生效，可随时重新授权。\n'
          '设备会话目前不在此 UI 中，撤销需由原生/设备侧完成。',
      spoken: spoken,
    );
    if (!go) return;
    // No Dart-side device session exists yet; do not fake a revoke.
    if (!mounted) return;
    setState(() => _notice = '撤销授权需要在原生设备会话中完成，当前 Flutter 侧未接入会话入口');
    if (fromVoice) {
      // Speech path is bound to the same confirmation; nothing is mutated.
    }
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connected = _isConnected;
    final snap = _snapshot;
    final status = snap?.status;

    return Card(
      key: const ValueKey('overlay-panel'),
      child: Padding(
        padding: const EdgeInsets.all(StSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  connected ? Icons.lan_rounded : Icons.lan_outlined,
                  size: 18,
                  color: connected
                      ? StColors.greenKey
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: StSpace.xs),
                const Text('设备网络', style: StType.title),
                const Spacer(),
                IconButton(
                  key: const ValueKey('overlay-refresh'),
                  tooltip: '刷新',
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy ? null : _refreshAll,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: StSpace.xs),
            Text(
              '连接状态：${_stateText()}',
              key: const ValueKey('overlay-connection-state'),
              style: StType.body.copyWith(
                color: connected ? StColors.greenKey : scheme.onSurface,
              ),
            ),
            const SizedBox(height: StSpace.xs),
            Text(
              _configuredText(),
              key: const ValueKey('overlay-configured-state'),
              style: StType.caption,
            ),
            const SizedBox(height: StSpace.sm),
            Wrap(
              spacing: StSpace.sm,
              runSpacing: StSpace.xs,
              children: [
                OutlinedButton(
                  key: const ValueKey('overlay-provision'),
                  onPressed: _busy || _profile == null ? null : _provision,
                  child: const Text('配置 Gate'),
                ),
                FilledButton(
                  key: const ValueKey('overlay-connect'),
                  onPressed: _busy || _profile == null || _configured == false
                      ? null
                      : _connect,
                  child: const Text('连接'),
                ),
                OutlinedButton(
                  key: const ValueKey('overlay-disconnect'),
                  onPressed: _busy ? null : _disconnect,
                  child: const Text('断开'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('overlay-voice'),
                  onPressed: _busy || _listening ? null : _voice,
                  icon: Icon(
                    _listening ? Icons.graphic_eq : Icons.mic_none,
                    size: 18,
                  ),
                  label: Text(_listening ? '正在听…' : '语音指令'),
                ),
              ],
            ),
            if (_profile != null) ...[
              const SizedBox(height: StSpace.xs),
              Text('配置：${_profile!.profileId}', style: StType.caption),
            ] else if (_profileLoaded) ...[
              const SizedBox(height: StSpace.xs),
              Text(
                '未找到 overlay profile 引用（${_store.description}），连接与配置入口已禁用。',
                key: const ValueKey('overlay-no-profile'),
                style: StType.caption,
              ),
            ],
            if (_notice != null) ...[
              const SizedBox(height: StSpace.sm),
              Text(
                _notice!,
                key: const ValueKey('overlay-notice'),
                style: StType.caption.copyWith(color: scheme.primary),
              ),
            ],
            if (_apiAttempted) ...[
              const SizedBox(height: StSpace.md),
              const Divider(height: 1),
              const SizedBox(height: StSpace.sm),
              if (_apiError != null)
                Text(
                  '设备网络状态不可用：$_apiError',
                  key: const ValueKey('overlay-api-error'),
                  style: StType.caption.copyWith(color: scheme.error),
                )
              else if (status == null)
                const LinearProgressIndicator()
              else
                _statusBlock(status),
              const SizedBox(height: StSpace.sm),
              ..._deviceList(snap),
              if (snap != null) _aclList(snap),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statusBlock(OverlayNetworkStatus status) {
    return Column(
      key: const ValueKey('overlay-network-status'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Gate：${status.gateOpen ? '开启' : '关闭'} · 虚拟网段 '
          '${status.virtualCidr.isEmpty ? '未知' : status.virtualCidr} · '
          '${status.enabled ? '已启用' : '未启用'}',
          style: StType.caption,
        ),
        const SizedBox(height: StSpace.xs),
        Text(
          '设备 ${status.deviceCount}（在线 ${status.onlineDevices}，已撤销 '
          '${status.revokedDevices}） · ACL ${status.aclCount} 条',
          key: const ValueKey('overlay-network-counts'),
          style: StType.caption,
        ),
      ],
    );
  }

  List<Widget> _deviceList(OverlayNetworkSnapshot? snap) {
    if (snap == null) return const [];
    final devices = snap.devices;
    return [
      const SizedBox(height: StSpace.sm),
      Text('已授权设备（来自 ACL）', style: StType.label),
      const SizedBox(height: StSpace.xs),
      if (devices.isEmpty)
        Text(
          '暂无已授权设备',
          key: const ValueKey('overlay-devices-empty'),
          style: StType.caption,
        )
      else
        for (final d in devices) _deviceTile(d),
    ];
  }

  Widget _deviceTile(OverlayAuthorizedDevice d) {
    final ip = d.virtualIp.isEmpty ? '未上报' : d.virtualIp;
    final ssh = d.allowsSsh ? '已授权' : '未授权';
    return ListTile(
      key: ValueKey('overlay-device-${d.deviceId}'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(
        d.allowsSsh ? Icons.terminal_rounded : Icons.devices_rounded,
        size: 20,
      ),
      title: Text(d.label, style: StType.body),
      subtitle: Text(
        'IP $ip · SSH $ssh · ACL ${d.aclIds.length} 条',
        style: StType.caption,
      ),
    );
  }

  Widget _aclList(OverlayNetworkSnapshot snap) {
    final acls = snap.acls;
    if (acls.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: StSpace.sm),
        child: Text(
          'ACL：无规则（默认拒绝）',
          key: const ValueKey('overlay-acl-empty'),
          style: StType.caption,
        ),
      );
    }
    final active = acls.where((a) => a.active).toList();
    final shown = active.take(5).toList();
    final hidden = active.length - shown.length;
    final inactive = acls.length - active.length;
    return Padding(
      padding: const EdgeInsets.only(top: StSpace.sm),
      child: Column(
        key: const ValueKey('overlay-acl-list'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ACL（有效 ${active.length} / 共 ${acls.length}）',
            style: StType.label,
          ),
          const SizedBox(height: StSpace.xs),
          for (final a in shown)
            Text(
              '${a.fromDeviceId} → ${a.toDeviceId} · ${a.service}'
              '${a.expiresAtMs != null ? ' · 到期 ${DateTime.fromMillisecondsSinceEpoch(a.expiresAtMs!).toLocal().toString().substring(0, 16)}' : ''}',
              key: ValueKey('overlay-acl-${a.aclId}'),
              style: StType.caption,
            ),
          if (hidden > 0) Text('… 另有 $hidden 条有效 ACL', style: StType.caption),
          if (inactive > 0) Text('$inactive 条已撤销/过期', style: StType.caption),
        ],
      ),
    );
  }
}

/// Text fallback used when speech recognition is unavailable or silent.
/// Owns its controller so it is disposed with the dialog's own state.
class _OverlayCommandDialog extends StatefulWidget {
  const _OverlayCommandDialog({required this.reason});

  final String reason;

  @override
  State<_OverlayCommandDialog> createState() => _OverlayCommandDialogState();
}

class _OverlayCommandDialogState extends State<_OverlayCommandDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('语音设备网络指令'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.reason, style: StType.caption),
          const SizedBox(height: StSpace.sm),
          TextField(
            key: const ValueKey('overlay-voice-command-field'),
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: '连接设备网络 / 断开设备网络 / SSH 到 服务器',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('overlay-voice-command-submit'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('执行'),
        ),
      ],
    );
  }
}
