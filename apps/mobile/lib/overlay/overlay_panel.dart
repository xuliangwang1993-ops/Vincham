import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../platform/speech_listener.dart';
import '../platform/url_opener.dart';
import 'overlay_channel.dart';
import 'overlay_channel_client.dart';
import 'overlay_network_api.dart';
import 'overlay_profile_store.dart';
import 'overlay_voice.dart';

/// Vincham overlay network card shown inside the Gate bridge area.
///
/// Displays the connection state reported by `vincham/overlay` and the
/// authorized devices / virtual IP / SSH / ACL data returned by the Gate
/// `gate_network` control plane. Voice intents are limited to connect,
/// disconnect, SSH to an authorized device and revoking an authorization;
/// authorization changes always require an explicit confirmation.
class OverlayPanel extends StatefulWidget {
  const OverlayPanel({
    super.key,
    this.channel,
    this.api,
    this.profileStore,
    this.listen,
    this.openUrl,
    this.onOpenUrl,
  });

  final OverlayChannel? channel;
  final OverlayNetworkApi? api;
  final OverlayProfileStore? profileStore;
  final Future<String?> Function()? listen;
  final bool Function(String url)? openUrl;

  /// Optional async opener (used on iOS where `openReturnUrl` is available).
  final Future<bool> Function(String url)? onOpenUrl;

  @override
  State<OverlayPanel> createState() => _OverlayPanelState();
}

class _OverlayPanelState extends State<OverlayPanel> {
  late final OverlayChannel _channel = widget.channel ?? MethodChannelOverlay();
  late final OverlayNetworkApi _api = widget.api ?? OverlayNetworkApi();
  late final OverlayProfileStore _store =
      widget.profileStore ?? const FileOverlayProfileStore();

  OverlayProfileConfig? _profile;
  bool _profileLoaded = false;
  OverlayChannelResult? _conn;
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
    // Without a local profile there is nothing on this device to connect, so
    // do not poll the backend until the user asks for a refresh.
    if (profile == null && _api.session == null) return;
    await _refreshChannel();
    await _refreshNetwork();
  }

  Future<void> _refreshChannel() async {
    // Without a configured profile the channel cannot be used; never show a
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
    // The default backend URL points at the local development host; only
    // query it automatically when a profile is configured.
    if (!force && _profile == null && _api.session == null) return;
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

  /// Connection state to display. Missing profile or unavailable channel can
  /// never read as connected.
  OverlayConnectionState? get _effectiveState {
    if (!_profileLoaded) return null;
    if (_profile == null) return null;
    final c = _conn;
    if (c == null) return null;
    if (!c.channelAvailable) return OverlayConnectionState.error;
    return c.state;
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
      _effectiveState == OverlayConnectionState.connected &&
      (_conn?.ok ?? false);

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

  Future<bool> _confirm(String title, String body, {Key? yesKey}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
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
    final listen = widget.listen;
    final canSpeak = listen != null || speechRecognitionSupported;
    String? text;
    if (canSpeak) {
      setState(() {
        _listening = true;
        _notice = '请说出指令，例如“连接设备网络”“SSH 到 服务器”';
      });
      try {
        text = await (listen ?? listenOnce)();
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
    await _handleIntent(parseOverlayVoiceIntent(text));
  }

  Future<String?> _askCommand({required bool speechTried}) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('语音设备网络指令'),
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
              key: const ValueKey('overlay-voice-command-field'),
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '连接设备网络 / 断开设备网络 / SSH 到 服务器',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('overlay-voice-command-submit'),
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('执行'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _handleIntent(OverlayVoiceIntent intent) async {
    switch (intent.action) {
      case OverlayVoiceAction.unsupported:
        setState(() => _notice = intent.reason);
      case OverlayVoiceAction.connect:
        await _voiceConnect();
      case OverlayVoiceAction.disconnect:
        await _voiceDisconnect();
      case OverlayVoiceAction.ssh:
        await _voiceSsh(intent.deviceQuery);
      case OverlayVoiceAction.revokeAuthorization:
        await _voiceRevoke(intent.deviceQuery);
    }
  }

  Future<void> _voiceConnect() async {
    if (_profile == null) {
      setState(() => _notice = '缺少 overlay profile 配置，无法连接');
      return;
    }
    final go = await _confirm(
      '连接设备网络',
      '将通过 overlay 通道连接配置 ${_profile!.profileId}。确认连接？',
    );
    if (!go) return;
    await _connect();
  }

  Future<void> _voiceDisconnect() async {
    final go = await _confirm('断开设备网络', '将断开当前 overlay 连接。确认断开？');
    if (!go) return;
    await _disconnect();
  }

  OverlayAuthorizedDevice? _matchDevice(String query) {
    final snap = _snapshot;
    if (snap == null) return null;
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    for (final d in snap.devices) {
      if (d.deviceId.toLowerCase() == q ||
          d.label.toLowerCase() == q ||
          d.displayName.toLowerCase() == q) {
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

  Future<void> _voiceSsh(String query) async {
    if (_snapshot == null) {
      setState(() => _notice = '设备列表尚未加载，无法 SSH');
      return;
    }
    final device = _matchDevice(query);
    if (device == null) {
      setState(() => _notice = '未找到已授权设备：$query');
      return;
    }
    if (!device.allowsSsh) {
      setState(() => _notice = '设备 ${device.label} 没有 SSH 授权');
      return;
    }
    final ip = device.virtualIp;
    if (ip.isEmpty) {
      setState(() => _notice = '设备 ${device.label} 未上报虚拟 IP（需要设备会话 discover）');
      return;
    }
    final port = device.sshPort;
    if (port == null) {
      setState(() => _notice = '设备 ${device.label} 未上报 SSH 服务端口');
      return;
    }
    final url = 'ssh://$ip:$port';
    final go = await _confirm(
      'SSH 到 ${device.label}',
      '已授权设备 ${device.label}\n虚拟地址：$ip\nSSH：$ip:$port\n\n只会打开 SSH 客户端，不在应用内执行任何命令。',
    );
    if (!go) return;
    final opened = await _open(url);
    if (!mounted) return;
    setState(
      () => _notice = opened ? '已请求打开 SSH：$ip:$port' : '无法在此平台打开 SSH：$url',
    );
  }

  Future<void> _voiceRevoke(String query) async {
    if (_snapshot == null) {
      setState(() => _notice = '设备列表尚未加载，无法撤销授权');
      return;
    }
    final device = _matchDevice(query);
    if (device == null) {
      setState(() => _notice = '未找到已授权设备：$query');
      return;
    }
    await _revokeDevice(device, fromVoice: true);
  }

  Future<void> _revokeDevice(
    OverlayAuthorizedDevice device, {
    bool fromVoice = false,
  }) async {
    if (device.aclIds.isEmpty) {
      setState(() => _notice = '设备 ${device.label} 没有可撤销的授权');
      return;
    }
    final go = await _confirm(
      '撤销对 ${device.label} 的授权',
      '将撤销 ${device.aclIds.length} 条 ACL 授权（${device.aclIds.join('、')}）。\n'
          '这是授权变更，确认后会立即生效，可随时重新授权。',
    );
    if (!go) return;
    if (_api.session == null) {
      setState(() => _notice = '未配置设备会话，无法撤销授权');
      return;
    }
    try {
      for (final aclId in device.aclIds) {
        await _api.revokeAcl(aclId);
      }
      if (!mounted) return;
      setState(
        () => _notice = fromVoice
            ? '已撤销对 ${device.label} 的授权'
            : '已撤销 ${device.aclIds.length} 条授权',
      );
    } on OverlayApiException catch (e) {
      if (!mounted) return;
      setState(() => _notice = '撤销授权失败：${e.message}');
    }
    await _refreshNetwork();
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
            const SizedBox(height: StSpace.sm),
            Wrap(
              spacing: StSpace.sm,
              runSpacing: StSpace.xs,
              children: [
                FilledButton(
                  key: const ValueKey('overlay-connect'),
                  onPressed: _busy || _profile == null ? null : _connect,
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
                '未找到 overlay profile 配置（${_store.description}），连接入口已禁用。',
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
              if (snap != null && snap.note.isNotEmpty) ...[
                const SizedBox(height: StSpace.xs),
                Text(
                  snap.note,
                  key: const ValueKey('overlay-network-note'),
                  style: StType.caption.copyWith(color: StColors.warning),
                ),
              ],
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
      Text('已授权设备', style: StType.label),
      const SizedBox(height: StSpace.xs),
      if (devices.isEmpty)
        Text(
          '暂无已授权设备',
          key: const ValueKey('overlay-devices-empty'),
          style: StType.caption,
        )
      else
        for (final d in devices)
          _deviceTile(d, hasSession: _api.session != null),
    ];
  }

  Widget _deviceTile(OverlayAuthorizedDevice d, {required bool hasSession}) {
    final ip = d.virtualIp.isEmpty ? '未上报' : d.virtualIp;
    final ssh = !d.allowsSsh
        ? '未授权'
        : (d.sshPort != null ? '${d.virtualIp}:${d.sshPort}' : '已授权（端口未上报）');
    final online = d.online == null ? '' : (d.online! ? ' · 在线' : ' · 离线');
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
        'IP $ip · SSH $ssh$online · ACL ${d.aclIds.length} 条',
        style: StType.caption,
      ),
      trailing: hasSession && d.aclIds.isNotEmpty
          ? TextButton(
              key: ValueKey('overlay-revoke-${d.deviceId}'),
              onPressed: _busy ? null : () => _revokeDevice(d),
              child: const Text('撤销授权'),
            )
          : null,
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
