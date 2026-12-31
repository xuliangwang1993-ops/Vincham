import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../components/st_card.dart';
import '../design/soundtitle_tokens.dart';
import '../platform/speech_listener.dart';
import '../platform/url_opener.dart';
import '../port/mic_occupancy.dart';
import '../services/gate_hub_client.dart';

/// Gate hub panel: mic strip (top), connected services with heartbeat (middle),
/// searchable collapsible provider catalog + custom MCP connection (bottom).
///
/// Moved here from the Port page: Gate owns the mic and MCP connections.
class GateHubPanel extends StatefulWidget {
  const GateHubPanel({
    super.key,
    this.hub,
    this.micProvider,
    this.pollInterval = const Duration(seconds: 4),
    this.openUrl,
    this.listen,
    this.clock,
    this.embedded = false,
    this.leading = const <Widget>[],
    this.trailing = const <Widget>[],
  });

  final GateHubClient? hub;
  final MicOccupancyProvider? micProvider;
  final Duration pollInterval;
  final bool Function(String url)? openUrl;
  final Future<String?> Function()? listen;
  final DateTime Function()? clock;

  /// When true the panel renders its sections as a plain [Column] without its
  /// own scroll view, header or pull-to-refresh, so the Gate tab can host it
  /// inside one scroll view together with the voice lock and authorisation.
  final bool embedded;

  /// Extra widgets shown above the mic strip when [embedded].
  final List<Widget> leading;

  /// Extra widgets shown below the custom connection when [embedded].
  final List<Widget> trailing;

  @override
  State<GateHubPanel> createState() => _GateHubPanelState();
}

class _GateHubPanelState extends State<GateHubPanel> {
  late final GateHubClient _hub = widget.hub ?? GateHubClient();
  late final MicOccupancyProvider _mic =
      widget.micProvider ?? createMicOccupancyProvider(_hub);

  Timer? _timer;
  bool _loading = true;
  bool _busy = false;
  bool _listening = false;
  String? _error;
  String? _notice;
  DateTime? _refreshedAt;

  MicOccupancySnapshot? _micSnap;
  List<HubApp> _apps = const [];
  List<CatalogService> _catalog = const [];

  final _search = TextEditingController();
  String _query = '';
  bool _providersOpen = false;
  bool _customOpen = false;
  final _customName = TextEditingController();
  final _customUrl = TextEditingController();
  bool _customMic = false;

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
    _search.dispose();
    _customName.dispose();
    _customUrl.dispose();
    super.dispose();
  }

  DateTime _now() => (widget.clock ?? DateTime.now)();

  Future<void> _refresh({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = _micSnap == null);
    try {
      final results = await Future.wait<Object>([
        _mic.snapshot(),
        _hub.fetchApps(),
        _hub.fetchCatalog(),
      ]);
      if (!mounted) return;
      setState(() {
        _micSnap = results[0] as MicOccupancySnapshot;
        _apps = results[1] as List<HubApp>;
        _catalog = results[2] as List<CatalogService>;
        _error = null;
        _loading = false;
        _refreshedAt = _now();
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is GateHubException ? e.message : '无法连接 Gate Hub：$e';
        _loading = false;
      });
    }
  }

  Future<void> _run(Future<MicActionOutcome> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    MicActionOutcome outcome;
    try {
      outcome = await action();
    } on Object catch (e) {
      outcome = MicActionOutcome(ok: false, message: '$e');
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = outcome.message.isEmpty
          ? (outcome.ok ? '已完成' : '操作失败')
          : outcome.message;
    });
    if (outcome.ok && outcome.url.isNotEmpty) _jump(outcome.url);
    await _refresh(silent: true);
  }

  void _jump(String url) {
    final opener = widget.openUrl ?? openExternalUrl;
    final ok = opener(url);
    if (!ok && mounted) {
      setState(() => _notice = '无法在此平台打开：$url');
    }
  }

  Future<void> _voiceSwitch() async {
    final listen = widget.listen;
    final canSpeak = listen != null || speechRecognitionSupported;
    String? text;
    if (canSpeak) {
      setState(() {
        _listening = true;
        _notice = '请说出指令，例如“把麦给 True Spectral”';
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
    final cmd = text.trim();
    await _run(() => _mic.voiceCommand(cmd));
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
      await _run(() => _mic.reclaimMic());
      return null;
    }
    return t;
  }

  Future<void> _connectCatalog(CatalogService s) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('连接 ${s.name}'),
        content: Text(
          '将向 Gate Hub 登记并探测 ${s.url}。\n\n说明：这是 Gate Hub 的连接登记与可达性探测，不是第三方 OAuth 授权；需要账号授权的服务仍要在对方页面完成授权。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('port-connect-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('开始连接'),
          ),
        ],
      ),
    );
    if (go != true) return;
    await _run(() async {
      final r = await _hub.connect({'catalog_id': s.id});
      final ok = r.ok && r.status != 'failed';
      return MicActionOutcome(
        ok: ok,
        message: ok
            ? '${s.name} 已连接'
            : '${s.name} 连接失败${r.message.isEmpty ? '' : '：${r.message}'}',
      );
    });
  }

  Future<void> _connectCustom() async {
    final name = _customName.text.trim();
    final url = _customUrl.text.trim();
    if (name.isEmpty || url.isEmpty) {
      setState(() => _notice = '请填写名称和地址');
      return;
    }
    await _run(() async {
      final r = await _hub.connect({
        'name': name,
        'url': url,
        'mic_capable': _customMic,
      });
      final ok = r.ok && r.status != 'failed';
      return MicActionOutcome(
        ok: ok,
        message: ok
            ? '$name 已登记并连接'
            : '$name 连接失败${r.message.isEmpty ? '' : '：${r.message}'}',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final banners = <Widget>[
      if (_error != null) ...[
        const SizedBox(height: StSpace.sm),
        _Banner(
          key: const ValueKey('port-error'),
          text: _error!,
          color: scheme.error,
          icon: Icons.error_outline,
        ),
      ],
      if (_notice != null) ...[
        const SizedBox(height: StSpace.sm),
        _Banner(
          key: const ValueKey('port-notice'),
          text: _notice!,
          color: scheme.primary,
          icon: Icons.info_outline,
          onClose: () => setState(() => _notice = null),
        ),
      ],
    ];
    final sections = <Widget>[
      const SizedBox(height: StSpace.md),
      _micStrip(scheme),
      const SizedBox(height: StSpace.lg),
      _services(scheme),
      const SizedBox(height: StSpace.lg),
      _providers(scheme),
      const SizedBox(height: StSpace.sm),
      _custom(scheme),
    ];
    if (widget.embedded) {
      return Column(
        key: const ValueKey('gate-hub-panel'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...widget.leading,
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_refreshedAt != null)
                  Text('更新 ${_fmtClock(_refreshedAt!)}', style: StType.caption),
                IconButton(
                  key: const ValueKey('port-refresh'),
                  tooltip: '刷新',
                  onPressed: () => _refresh(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
          ...banners,
          ...sections,
          ...widget.trailing,
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        key: const ValueKey('port-main-page'),
        padding: const EdgeInsets.fromLTRB(
          StSpace.md,
          StSpace.md,
          StSpace.md,
          StSpace.xl,
        ),
        children: [
          Row(
            children: [
              Text('Gate', style: StType.display),
              const Spacer(),
              if (_refreshedAt != null)
                Text('更新 ${_fmtClock(_refreshedAt!)}', style: StType.caption),
              IconButton(
                key: const ValueKey('port-refresh'),
                tooltip: '刷新',
                onPressed: () => _refresh(),
                icon: const Icon(Icons.refresh_rounded),
              ),
              const SizedBox(width: 40),
            ],
          ),
          ...banners,
          ...sections,
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- top
  Widget _micStrip(ColorScheme scheme) {
    final snap = _micSnap;
    return Column(
      key: const ValueKey('port-mic-strip'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.mic_none_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: StSpace.xs),
            Text('麦克风', style: StType.title),
            const Spacer(),
            if (snap != null && snap.holderName.isNotEmpty)
              Text('当前：${snap.holderName}', style: StType.caption),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        if (_loading && snap == null)
          const LinearProgressIndicator()
        else if (snap == null || snap.occupants.isEmpty)
          Text('暂无已登记的麦克风应用', style: StType.caption)
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final o in snap.occupants) ...[
                  _MicChip(
                    occupant: o,
                    onShortTap: () => _run(() => _mic.handMicTo(o.id)),
                    onLongPress: () {
                      if (o.url.isEmpty) {
                        setState(() => _notice = '${o.name} 没有登记页面地址');
                      } else {
                        _jump(o.url);
                      }
                    },
                  ),
                  const SizedBox(width: StSpace.sm),
                ],
              ],
            ),
          ),
        const SizedBox(height: StSpace.sm),
        Wrap(
          spacing: StSpace.sm,
          runSpacing: StSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('port-voice-switch'),
              onPressed: _busy || _listening ? null : _voiceSwitch,
              icon: Icon(
                _listening
                    ? Icons.graphic_eq
                    : Icons.record_voice_over_outlined,
                size: 18,
              ),
              label: Text(_listening ? '正在听…' : '语音切换'),
            ),
            TextButton.icon(
              key: const ValueKey('port-mic-reclaim'),
              onPressed: _busy ? null : () => _run(() => _mic.reclaimMic()),
              icon: const Icon(Icons.settings_backup_restore, size: 18),
              label: const Text('收回麦克风'),
            ),
          ],
        ),
        const SizedBox(height: StSpace.xs),
        Text(
          '短按交给该应用 · 长按打开它的页面。${_mic.limitationNote}',
          key: const ValueKey('port-mic-note'),
          style: StType.caption,
        ),
      ],
    );
  }

  // ------------------------------------------------------------- middle
  Widget _services(ColorScheme scheme) {
    final problems = _apps.where(_hasProblem).length;
    return Column(
      key: const ValueKey('port-connected-services'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('已连接服务', style: StType.title),
            const SizedBox(width: StSpace.sm),
            Text('${_apps.length} 个', style: StType.caption),
            const Spacer(),
            if (problems > 0)
              Text(
                '$problems 个有问题',
                key: const ValueKey('port-problem-count'),
                style: StType.caption.copyWith(color: scheme.error),
              ),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        if (_apps.isEmpty)
          StCard(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Text(
                _loading ? '加载中…' : '还没有已连接的服务，可在下方添加。',
                style: StType.body,
              ),
            ),
          )
        else
          StCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < _apps.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _ServiceTile(
                    app: _apps[i],
                    now: _now(),
                    onOpen: _apps[i].url.isEmpty
                        ? null
                        : () => _jump(_apps[i].url),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  static bool _hasProblem(HubApp a) =>
      !a.online || a.status == 'failed' || a.lastError.isNotEmpty;

  // ------------------------------------------------------------- bottom
  Widget _providers(ColorScheme scheme) {
    final q = _query.trim().toLowerCase();
    final available = _catalog.where((s) => !s.connected).where((s) {
      if (q.isEmpty) return true;
      return ('${s.name} ${s.category} ${s.summary} ${s.id}')
          .toLowerCase()
          .contains(q);
    }).toList();
    final groups = <String, List<CatalogService>>{};
    for (final s in available) {
      groups.putIfAbsent(s.category, () => []).add(s);
    }
    // Searching expands the section so matches are visible.
    final open = _providersOpen || q.isNotEmpty;
    return StCard(
      key: const ValueKey('port-providers'),
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              StSpace.md,
              StSpace.sm,
              StSpace.md,
              StSpace.sm,
            ),
            child: TextField(
              key: const ValueKey('port-provider-search'),
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜索可连接的服务',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          ListTile(
            key: const ValueKey('port-providers-toggle'),
            title: const Text('可连接的服务'),
            subtitle: Text('${available.length} 个未连接 · 按分类'),
            trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _providersOpen = !_providersOpen),
          ),
          if (open)
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Text('没有匹配的可连接服务', style: StType.caption),
              )
            else
              for (final entry in groups.entries)
                Column(
                  key: ValueKey('port-category-${entry.key}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        StSpace.md,
                        StSpace.sm,
                        StSpace.md,
                        0,
                      ),
                      child: Text(entry.key, style: StType.label),
                    ),
                    for (final s in entry.value)
                      ListTile(
                        key: ValueKey('port-provider-${s.id}'),
                        leading: Icon(
                          s.kind == 'mcp'
                              ? Icons.hub_outlined
                              : Icons.apps_outlined,
                        ),
                        title: Text(s.name),
                        subtitle: Text(
                          s.summary.isEmpty ? s.url : s.summary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: s.micCapable
                            ? const Icon(Icons.mic_none, size: 18)
                            : const Icon(Icons.add_link),
                        onTap: _busy ? null : () => _connectCatalog(s),
                      ),
                  ],
                ),
        ],
      ),
    );
  }

  Widget _custom(ColorScheme scheme) {
    return StCard(
      key: const ValueKey('port-custom'),
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          ListTile(
            key: const ValueKey('port-custom-toggle'),
            leading: const Icon(Icons.add_circle_outline),
            title: const Text('自定义连接'),
            trailing: Icon(_customOpen ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _customOpen = !_customOpen),
          ),
          if (_customOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                StSpace.md,
                0,
                StSpace.md,
                StSpace.md,
              ),
              child: Column(
                children: [
                  TextField(
                    key: const ValueKey('port-custom-name'),
                    controller: _customName,
                    decoration: const InputDecoration(labelText: '名称'),
                  ),
                  const SizedBox(height: StSpace.sm),
                  TextField(
                    key: const ValueKey('port-custom-url'),
                    controller: _customUrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: '地址（https://… 或 MCP 地址）',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('支持麦克风'),
                    value: _customMic,
                    onChanged: (v) => setState(() => _customMic = v),
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const ValueKey('port-custom-connect'),
                      onPressed: _busy ? null : _connectCustom,
                      child: const Text('登记并连接'),
                    ),
                  ),
                  const SizedBox(height: StSpace.xs),
                  Text(
                    '由 Gate Hub 登记并探测可达性；不包含第三方 OAuth 授权。',
                    style: StType.caption,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MicChip extends StatelessWidget {
  const _MicChip({
    required this.occupant,
    required this.onShortTap,
    required this.onLongPress,
  });

  final MicOccupant occupant;
  final VoidCallback onShortTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final holder = occupant.isHolder;
    return Semantics(
      button: true,
      selected: holder,
      label: occupant.name + (holder ? '，当前持有麦克风' : ''),
      child: Material(
        key: ValueKey('port-mic-chip-${occupant.id}'),
        color: holder ? scheme.primary : scheme.surfaceContainerHighest,
        shape: StadiumBorder(
          side: BorderSide(
            color: occupant.usingMicNow
                ? scheme.tertiary
                : scheme.outlineVariant,
            width: occupant.usingMicNow ? 2 : 1,
          ),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onShortTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: StSpace.md,
              vertical: StSpace.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  holder ? Icons.mic : Icons.mic_none,
                  size: 16,
                  color: holder ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: StSpace.xs),
                Text(
                  occupant.name,
                  style: TextStyle(
                    color: holder ? scheme.onPrimary : scheme.onSurface,
                    fontWeight: holder ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                if (occupant.usingMicNow) ...[
                  const SizedBox(width: StSpace.xs),
                  Icon(
                    Icons.fiber_manual_record,
                    size: 10,
                    color: scheme.tertiary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({required this.app, required this.now, this.onOpen});

  final HubApp app;
  final DateTime now;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final problem = _GateHubPanelState._hasProblem(app);
    final statusText = problem
        ? (app.status == 'failed' ? '连接失败' : (app.online ? '有异常' : '离线'))
        : '在线';
    final last = app.lastHeartbeat.isNotEmpty
        ? app.lastHeartbeat
        : app.updatedAt;
    return ListTile(
      key: ValueKey('port-service-${app.id}'),
      leading: Icon(
        problem ? Icons.error_outline : Icons.check_circle_outline,
        color: problem ? scheme.error : StColors.ok,
      ),
      title: Text(app.name.isEmpty ? app.id : app.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$statusText · ${app.kind == 'mcp' ? 'MCP' : '应用'}${app.micCapable ? ' · 支持麦克风' : ''}',
            style: TextStyle(color: problem ? scheme.error : null),
          ),
          Text('最近心跳 ${_fmtTime(last, now)}', style: StType.caption),
          if (app.lastError.isNotEmpty)
            Text(
              app.lastError,
              key: ValueKey('port-service-error-${app.id}'),
              style: StType.caption.copyWith(color: scheme.error),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
      trailing: onOpen == null ? null : const Icon(Icons.open_in_new, size: 18),
      onTap: onOpen,
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.text,
    required this.color,
    required this.icon,
    this.onClose,
  });

  final String text;
  final Color color;
  final IconData icon;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: StSpace.md,
        vertical: StSpace.sm,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(StRadius.sm),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: StSpace.sm),
          Expanded(child: Text(text)),
          if (onClose != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 16),
            ),
        ],
      ),
    );
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

String _fmtClock(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}';
}

String _fmtTime(String iso, DateTime now) {
  if (iso.isEmpty) return '未知';
  final t = DateTime.tryParse(iso);
  if (t == null) return iso;
  final l = t.toLocal();
  final diff = now.difference(t);
  final stamp =
      '${_two(l.month)}-${_two(l.day)} ${_two(l.hour)}:${_two(l.minute)}';
  if (diff.inMinutes < 1) return '$stamp（刚刚）';
  if (diff.inHours < 1) {
    return '$stamp（${diff.inMinutes} 分钟前）';
  }
  if (diff.inDays < 1) return '$stamp（${diff.inHours} 小时前）';
  return '$stamp（${diff.inDays} 天前）';
}
