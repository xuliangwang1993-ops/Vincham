import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../gate_lock/voice_lock_speech.dart';
import '../platform/url_opener.dart';
import 'overlay_channel.dart';
import 'overlay_channel_client.dart';
import 'overlay_profile_store.dart';
import 'overlay_voice.dart';

/// Vincham overlay network card shown inside the Gate bridge area.
///
/// - 「配置 Gate」calls `vincham/overlay` `provision(profileId)`. Native imports
///   the trusted bootstrap and signed profile into Keychain; Dart receives
///   `state` + `configured` only. Bootstrap is imported by the trusted native
///   host — the UI has no enrollment-token input.
/// - Devices / IP / SSH / ACL come from `overlayProfiles({profileId})`, which
///   returns `configured`, `state`, `devices` via the native session. Unknown
///   IP or SSH port is shown as 「未上报」.
/// - Revoking a device's authorization calls
///   `revokeCurrentProfile({profileId, deviceId})` after an explicit confirm;
///   only the profile's own device may be revoked (checked natively). On
///   failure the previous real device list and connection state are kept and
///   refreshed from the channel; nothing is assumed revoked.
/// - Voice uses [VoiceLockSpeech] → [parseOverlayVoiceIntent] with confirm.
class OverlayPanel extends StatefulWidget {
  const OverlayPanel({
    super.key,
    this.channel,
    this.profileStore,
    this.speech,
    this.openUrl,
    this.onOpenUrl,
  });

  final OverlayChannel? channel;
  final OverlayProfileStore? profileStore;

  /// Speech-to-text capture. Defaults to the app's existing platform speech
  /// pipeline ([PlatformVoiceLockSpeech]: Web Speech API / Vosk / iOS speech).
  final VoiceLockSpeech? speech;
  final bool Function(String url)? openUrl;
  final Future<bool> Function(String url)? onOpenUrl;

  @override
  State<OverlayPanel> createState() => _OverlayPanelState();
}

class _OverlayPanelState extends State<OverlayPanel> {
  late final OverlayChannel _channel = widget.channel ?? MethodChannelOverlay();
  late final OverlayProfileStore _store =
      widget.profileStore ?? const FileOverlayProfileStore();
  late final VoiceLockSpeech _speech =
      widget.speech ?? const PlatformVoiceLockSpeech();

  OverlayProfileConfig? _profile;
  bool _profileLoaded = false;
  OverlayChannelResult? _conn;

  /// From `provision`: true only when native reports a valid stored profile.
  bool? _configured;
  List<OverlayDeviceSummary>? _devices;

  /// True when the visible device list comes from an earlier successful
  /// `overlayProfiles` response because a later refresh failed (kept for
  /// honesty instead of wiping a known real list with a failure `devices: []`).
  bool _devicesStale = false;
  String? _devicesStaleReason;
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
    await _refreshDevices();
  }

  Future<void> _refreshChannel() async {
    if (_profile == null) {
      if (!mounted) return;
      setState(() => _conn = null);
      return;
    }
    final result = await _channel.status();
    if (!mounted) return;
    setState(() => _conn = result);
  }

  Future<void> _refreshDevices() async {
    final profile = _profile;
    if (profile == null) return;
    final result = await _channel.overlayProfiles(profile.profileId);
    if (!mounted) return;
    if (!result.channelAvailable) {
      // Channel missing: keep prior list (or empty) and never report connected.
      setState(() {
        _conn = result;
      });
      return;
    }
    setState(() {
      final failed =
          result.ok == false || result.state == OverlayConnectionState.error;
      if (!failed && result.devices != null) {
        // A successful call explicitly returned the authoritative device list
        // (including an empty list). Adopt it and clear staleness.
        _devices = result.devices;
        _devicesStale = false;
        _devicesStaleReason = null;
      } else {
        // Failure path (e.g. native returns `devices: []` on error): never wipe
        // a previously known list for this profile. Keep prior data and mark it
        // stale / unupdated, or leave null and report that nothing updated.
        final hasPrior = _devices != null && _devices!.isNotEmpty;
        _devices ??= const [];
        if (hasPrior) {
          _devicesStale = true;
          _devicesStaleReason = result.message.isNotEmpty
              ? result.message
              : (result.code.isNotEmpty ? result.code : '原生读取失败');
        } else {
          _devices = result.devices ?? _devices;
          _devicesStaleReason = result.message.isNotEmpty
              ? result.message
              : (result.code.isNotEmpty ? result.code : null);
        }
      }
      if (result.configured != null) _configured = result.configured;
      if (result.state == OverlayConnectionState.error &&
          result.code.isNotEmpty) {
        _conn = result;
      }
    });
  }

  Future<void> _refreshAll() async {
    await _refreshChannel();
    await _refreshDevices();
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
    await _refreshDevices();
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
    await _refreshDevices();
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

  OverlayDeviceSummary? _matchDevice(String query) {
    final devices = _devices;
    if (devices == null) return null;
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    for (final d in devices) {
      if (d.deviceId.toLowerCase() == q || d.label.toLowerCase() == q) {
        return d;
      }
    }
    for (final d in devices) {
      if (d.deviceId.toLowerCase().contains(q) ||
          d.label.toLowerCase().contains(q)) {
        return d;
      }
    }
    return null;
  }

  Future<void> _voiceSsh(String query, String spoken) async {
    if (_devices == null) {
      setState(() => _notice = '设备列表尚未加载，无法 SSH');
      return;
    }
    final device = _matchDevice(query);
    if (device == null) {
      setState(() => _notice = '未找到已授权设备：$query');
      return;
    }
    if (device.allowsSsh == false) {
      setState(() => _notice = '设备 ${device.label} 未获得 SSH 授权（缺少 ACL）');
      return;
    }
    if (device.allowsSsh == null) {
      setState(() => _notice = '设备 ${device.label} 的 SSH 授权状态未上报，未打开 SSH');
      return;
    }
    if (device.virtualIp.trim().isEmpty || device.sshPort == null) {
      setState(
        () => _notice =
            '识别到「$spoken」：设备 ${device.label} 已授权 SSH，但 IP / 端口未上报，未打开 SSH',
      );
      return;
    }
    final url = 'ssh://${device.virtualIp}:${device.sshPort}';
    final go = await _confirm(
      'SSH 到 ${device.label}',
      '已授权设备 ${device.label}\n虚拟地址：${device.virtualIp}\n'
          'SSH：${device.virtualIp}:${device.sshPort}\n\n'
          '只会打开 SSH 客户端，不在应用内执行任何命令。',
      spoken: spoken,
    );
    if (!go) return;
    final opened = await _open(url);
    if (!mounted) return;
    setState(
      () => _notice = opened
          ? '已请求打开 SSH：${device.virtualIp}:${device.sshPort}'
          : '无法在此平台打开 SSH：$url',
    );
  }

  Future<void> _voiceRevoke(String query, String spoken) async {
    final devices = _devices;
    if (devices == null) {
      setState(() => _notice = '设备列表尚未加载，无法撤销');
      return;
    }
    final own = devices.where((d) => d.isCurrentDevice).toList();
    if (own.isEmpty) {
      setState(() => _notice = '未上报当前 profile 自身设备，无法撤销');
      return;
    }
    final q = query.trim().toLowerCase();
    final matches = own
        .where(
          (d) =>
              q == '当前设备' ||
              q == '本机' ||
              d.deviceId.toLowerCase() == q ||
              d.label.toLowerCase() == q ||
              d.deviceId.toLowerCase().contains(q) ||
              d.label.toLowerCase().contains(q),
        )
        .toList();
    if (matches.isEmpty) {
      setState(() => _notice = '只能撤销该 profile 自身的设备，「$query」不是当前设备');
      return;
    }
    await _revokeDevice(matches.first, spoken: spoken);
  }

  Future<bool> _open(String url) async {
    final asyncOpener = widget.onOpenUrl;
    if (asyncOpener != null) {
      try {
        return await asyncOpener(url);
      } on Object {
        return false;
      }
    }
    return (widget.openUrl ?? openExternalUrl)(url);
  }

  Future<void> _revokeDevice(
    OverlayDeviceSummary device, {
    String? spoken,
  }) async {
    if (_busy) return;
    final profile = _profile;
    if (profile == null) {
      setState(() => _notice = '未配置 overlay profile，无法撤销');
      return;
    }
    // Only the profile's own device: the current native device id when known,
    // otherwise the single device entry whose deviceId matches `device` — the
    // native side enforces "only this profile's own device" as well. In the UI
    // we offer revoke only on the profile's own device row.
    final go = await _confirm(
      '撤销当前设备授权',
      '将从 ${profile.profileId} 撤销设备 ${device.label}（${device.deviceId}）的当前授权。\n'
          '仅限该 profile 自身的设备。确认撤销？',
      spoken: spoken,
    );
    if (!go) return;
    setState(() => _busy = true);
    final result = await _channel.revokeCurrentProfile(
      profile.profileId,
      device.deviceId,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      // On failure do NOT clear or overwrite the real device list or
      // connection state; show the real error message and refresh below.
      if (result.ok && result.state != OverlayConnectionState.error) {
        _conn = result;
        _notice = '已撤销 ${device.label} 的当前授权';
      } else {
        final detail = result.message.isNotEmpty
            ? result.message
            : (result.code.isNotEmpty ? result.code : '撤销失败');
        _notice = '撤销失败：$detail';
      }
    });
    // Always refresh from the real channel after an attempt.
    await _refreshChannel();
    await _refreshDevices();
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connected = _isConnected;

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
            if (_profile != null) ...[
              const SizedBox(height: StSpace.md),
              const Divider(height: 1),
              const SizedBox(height: StSpace.sm),
              ..._deviceList(),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _deviceList() {
    final devices = _devices;
    return [
      Text(
        '设备与路由（原生会话）',
        key: const ValueKey('overlay-devices-title'),
        style: StType.label,
      ),
      if (_devicesStale) ...[
        const SizedBox(height: StSpace.xs),
        Text(
          '上次刷新失败，以下为上次的真实设备列表（已过期、未更新）'
          '${_devicesStaleReason != null ? '：$_devicesStaleReason' : ''}',
          key: const ValueKey('overlay-devices-stale'),
          style: StType.caption.copyWith(color: StColors.warning),
        ),
      ] else if (_devicesStaleReason != null &&
          (devices == null || devices.isEmpty)) ...[
        const SizedBox(height: StSpace.xs),
        Text(
          '设备列表刷新失败，暂无更新后的数据：$_devicesStaleReason',
          key: const ValueKey('overlay-devices-refresh-failed'),
          style: StType.caption.copyWith(color: StColors.warning),
        ),
      ],
      const SizedBox(height: StSpace.xs),
      if (devices == null)
        Text('设备列表加载中…', style: StType.caption)
      else if (devices.isEmpty)
        Text(
          '暂无可显示的设备',
          key: const ValueKey('overlay-devices-empty'),
          style: StType.caption,
        )
      else
        for (final d in devices) _deviceTile(d),
    ];
  }

  Widget _deviceTile(OverlayDeviceSummary d) {
    final online = d.revoked
        ? '已撤销'
        : (d.online == null ? '' : (d.online! ? ' · 在线' : ' · 离线'));
    // Never offer revoke off a stale list snapshot.
    final canRevokeSelf = d.isCurrentDevice && !d.revoked && !_devicesStale;
    return ListTile(
      key: ValueKey('overlay-device-${d.deviceId}'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(
        d.allowsSsh == true ? Icons.terminal_rounded : Icons.devices_rounded,
        size: 20,
      ),
      title: Text(d.label, style: StType.body),
      subtitle: Text(
        'IP ${d.ipText} · SSH ${d.sshText}$online · ACL ${d.aclIds.length} 条',
        style: StType.caption,
      ),
      trailing: canRevokeSelf
          ? TextButton(
              key: ValueKey('overlay-revoke-${d.deviceId}'),
              onPressed: _busy ? null : () => _revokeDevice(d),
              child: const Text('撤销'),
            )
          : null,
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
