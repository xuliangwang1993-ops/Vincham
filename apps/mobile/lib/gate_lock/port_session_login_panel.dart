import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../port/port_session_store.dart';

/// Port login used by the gate voice lock.
///
/// The lock uses the Port session to check the voiceprint (all platforms) and,
/// on Windows, to transcribe the spoken passphrase. Logging in here never
/// unlocks gate by itself.
class PortSessionLoginPanel extends StatefulWidget {
  const PortSessionLoginPanel({
    super.key,
    this.session,
    this.dark = false,
    this.compact = false,
  });

  final PortSessionStore? session;

  /// Dark styling for the lock view.
  final bool dark;
  final bool compact;

  @override
  State<PortSessionLoginPanel> createState() => _PortSessionLoginPanelState();
}

class _PortSessionLoginPanelState extends State<PortSessionLoginPanel> {
  late final PortSessionStore _s = widget.session ?? PortSessionStore.instance;
  final TextEditingController _pass = TextEditingController();
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _s.addListener(_refresh);
    if (!_s.isLoaded) _s.load();
  }

  @override
  void dispose() {
    _s.removeListener(_refresh);
    _pass.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _login() async {
    final p = _pass.text.trim();
    if (p.isEmpty) {
      setState(() => _status = '请输入 Port 访问口令');
      return;
    }
    setState(() {
      _busy = true;
      _status = '正在登录 Port…';
    });
    final res = await _s.login(p);
    if (!mounted) return;
    _pass.clear();
    setState(() {
      _busy = false;
      _status = res.ok ? '已登录 Port' : res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.dark ? Colors.white70 : StColors.mutedForeground;
    final small = StType.caption.copyWith(color: fg);
    if (_s.isSignedIn) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_done_outlined,
            size: 16,
            color: StColors.ok,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              'Port 已登录：可核对声纹${widget.compact ? '' : '；Windows 用 Port 后端识别口令'}',
              key: const ValueKey('port-session-state'),
              style: small,
            ),
          ),
          TextButton(
            key: const ValueKey('port-session-signout'),
            onPressed: _busy ? null : () => _s.signOut(),
            child: const Text('退出'),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Port 未登录：声纹无法核对'
          '；Windows 需要登录 Port 才能识别口令。登录本身不会开锁。',
          key: const ValueKey('port-session-state'),
          style: small,
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('port-session-passcode'),
                controller: _pass,
                obscureText: true,
                style: widget.dark
                    ? const TextStyle(color: Colors.white)
                    : StType.body,
                onSubmitted: (_) => _login(),
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  hintText: 'Port 访问口令',
                  hintStyle: TextStyle(
                    color: widget.dark
                        ? Colors.white38
                        : StColors.textTertiary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const ValueKey('port-session-login'),
              onPressed: _busy ? null : _login,
              child: Text(_busy ? '登录中…' : '登录 Port'),
            ),
          ],
        ),
        if (_status != null)
          Text(
            _status!,
            key: const ValueKey('port-session-status'),
            style: small,
          ),
      ],
    );
  }
}
