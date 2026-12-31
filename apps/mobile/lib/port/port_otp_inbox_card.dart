import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../gate_lock/port_lock_audio.dart';
import '../gate_lock/voice_lock_speech.dart';
import 'port_otp_client.dart';
import 'port_session_store.dart';

/// Records the spoken passphrase and returns the backend's one-time
/// unlock grant (empty when verification failed).
typedef OtpGrantRequester = Future<({String grant, String message})> Function();

/// Default: reuse the gate voice lock capture (records WAV on iOS / Android /
/// Windows) and upload it to Port /api/lock/verify, which issues the grant.
Future<({String grant, String message})> defaultOtpGrantRequester({
  VoiceLockSpeech? speech,
  PortLockAudioVerifier? verifier,
}) async {
  final attempt = await (speech ?? const PlatformVoiceLockSpeech()).capture();
  final wav = attempt.wavBytes;
  if (wav == null || wav.isEmpty) {
    return (
      grant: '',
      message: attempt.message.isEmpty
          ? '此平台无法上传录音，请在 iPhone 或 Windows 应用里朗读口令'
          : attempt.message,
    );
  }
  final res = await (verifier ?? PortLockAudioVerifier.instance).verify(
    wav,
    purpose: 'otp_read',
  );
  if (res == null) return (grant: '', message: '请先登录 Port');
  if (res.unlockGrant.isEmpty) {
    final why = res.voiceprintStatus == 'mismatched'
        ? '声纹不匹配'
        : (res.transcript.isEmpty ? '没有听清' : '口令不对');
    return (grant: '', message: '$why，未读取验证码');
  }
  return (grant: res.unlockGrant, message: '');
}

/// Port card: "收到验证码 · 来自 XX".
///
/// Polls GET /api/otp/pending (no codes) while the app is in the foreground.
/// Tapping asks the user to read the passphrase, exchanges the resulting
/// unlock grant for the codes at GET /api/otp/latest, copies the oldest code
/// to the clipboard and clears it from the screen after [showFor].
class PortOtpInboxCard extends StatefulWidget {
  const PortOtpInboxCard({
    super.key,
    this.client,
    this.session,
    this.requestGrant,
    this.pollInterval = const Duration(seconds: 5),
    this.showFor = const Duration(seconds: 60),
  });

  final PortOtpClient? client;
  final PortSessionStore? session;
  final OtpGrantRequester? requestGrant;
  final Duration pollInterval;
  final Duration showFor;

  @override
  State<PortOtpInboxCard> createState() => _PortOtpInboxCardState();
}

class _PortOtpInboxCardState extends State<PortOtpInboxCard>
    with WidgetsBindingObserver {
  late final PortOtpClient _client = widget.client ?? PortOtpClient();
  late final PortSessionStore _session =
      widget.session ?? PortSessionStore.instance;
  Timer? _timer;
  OtpPendingResult? _pending;
  bool _busy = false;
  String _status = '';
  List<OtpCodeItem> _revealed = const <OtpCodeItem>[];
  Timer? _clearTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_onSession);
    unawaited(_session.load().then((_) => _refresh()));
    _startPolling();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _clearTimer?.cancel();
    _session.removeListener(_onSession);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      unawaited(_refresh());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _onSession() {
    if (mounted) unawaited(_refresh());
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(widget.pollInterval, (_) => unawaited(_refresh()));
  }

  Future<void> _refresh() async {
    if (!_session.isSignedIn) {
      if (mounted && _pending != null) setState(() => _pending = null);
      return;
    }
    final r = await _client.pending(_session.token);
    if (!mounted) return;
    if (r.unauthorized) {
      await _session.markExpired();
      return;
    }
    if (r.ok) setState(() => _pending = r);
  }

  Future<void> _onTap() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '请朗读声音锁口令…';
    });
    try {
      final g = await (widget.requestGrant ?? defaultOtpGrantRequester)();
      if (!mounted) return;
      if (g.grant.isEmpty) {
        setState(() => _status = g.message.isEmpty ? '未通过验证' : g.message);
        return;
      }
      setState(() => _status = '正在读取验证码…');
      final res = await _client.latest(_session.token, g.grant);
      if (!mounted) return;
      if (!res.ok) {
        setState(() {
          _status = res.locked
              ? 'Gate 已锁定，验证码仍加密排队；解锁后请再朗读一次'
              : (res.message.isEmpty ? '读取失败 (HTTP ${res.httpStatus})' : res.message);
        });
        return;
      }
      if (res.items.isEmpty) {
        setState(() => _status = '没有待读取的验证码（可能已过期）');
        return;
      }
      final first = res.items.first;
      await Clipboard.setData(ClipboardData(text: first.code));
      if (!mounted) return;
      setState(() {
        _revealed = res.items;
        _status = '已复制到剪贴板，${widget.showFor.inSeconds} 秒后自动清除';
      });
      _clearTimer?.cancel();
      _clearTimer = Timer(widget.showFor, _clearRevealed);
    } finally {
      if (mounted) setState(() => _busy = false);
      unawaited(_refresh());
    }
  }

  void _clearRevealed() {
    if (!mounted) return;
    setState(() {
      _revealed = const <OtpCodeItem>[];
      _status = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final hasPending = pending != null && pending.count > 0;
    if (!hasPending && _revealed.isEmpty && _status.isEmpty) {
      return const SizedBox.shrink();
    }
    final sender = hasPending ? pending.items.first.senderLabel : '';
    return Card(
      key: const ValueKey('port-otp-inbox-card'),
      child: Padding(
        padding: const EdgeInsets.all(StSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasPending)
              ListTile(
                key: const ValueKey('port-otp-inbox-tile'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sms_outlined, color: StColors.accent),
                title: Text(
                  pending.count > 1
                      ? '收到验证码 · 来自 $sender（共 ${pending.count} 条）'
                      : '收到验证码 · 来自 $sender',
                ),
                subtitle: Text(
                  pending.locked ? 'Gate 已锁定：验证码加密排队中，解锁后朗读口令读取' : '点按后朗读口令，验证通过后显示并复制',
                ),
                trailing: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.record_voice_over_outlined),
                onTap: _busy ? null : _onTap,
              ),
            for (final item in _revealed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
                child: SelectableText(
                  '${item.code}  · 来自 ${item.senderLabel}',
                  key: ValueKey('port-otp-code-${item.code}'),
                  style: StType.title,
                ),
              ),
            if (_status.isNotEmpty) Text(_status, style: StType.caption),
            if (_revealed.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _clearRevealed,
                  child: const Text('清除'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
