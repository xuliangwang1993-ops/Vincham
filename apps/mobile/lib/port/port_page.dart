import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../bridge/generated/totp_vault.dart';
import '../design/soundtitle_tokens.dart';
import '../gate_lock/voice_lock_speech.dart';
import '../platform/url_opener.dart';

/// One authorization target in the Port dropdown.
class PortAuthTarget {
  const PortAuthTarget({
    required this.id,
    required this.label,
    this.returnUrl = '',
  });

  final String id;
  final String label;
  final String returnUrl;
}

/// Result of fetching the second-factor authenticator info after 授权.
///
/// The backend capability (registered browser authenticators) is not wired
/// yet: the default fetcher reports the concrete missing capability instead of
/// fabricating authenticator entries.
class PortAuthFetchResult {
  const PortAuthFetchResult({
    required this.ok,
    required this.authenticators,
    this.message = '',
  });

  final bool ok;
  final List<String> authenticators;
  final String message;
}

typedef PortAuthFetcher = Future<PortAuthFetchResult> Function(
  PortAuthTarget target,
);

/// Port tab (accepted four-page spec): 授权下拉框 + 授权按钮.
///
/// After 授权: fetch registered browser authenticator 2FA info and show it;
/// the Apple SMS is auto-popped and shown; keyboard auto-opens and the mic
/// auto-starts; the read-out text is shown and compared with the 2FA info;
/// on pass, auto-jump to the page the 2FA needs to enter; on failure stay on
/// Port with the concrete reason.
class PortPage extends StatefulWidget {
  const PortPage({
    super.key,
    this.totpAccountsLoader,
    this.targetsLoader,
    this.authFetcher,
    this.speech,
    this.onOpenUrl,
    this.autoStartVoice = true,
  });

  final Future<List<TotpAccountSummary>> Function()? totpAccountsLoader;

  /// Authorization targets for the dropdown (tests / host injection).
  final Future<List<PortAuthTarget>> Function()? targetsLoader;

  /// Fetches browser authenticator 2FA info after 授权.
  final PortAuthFetcher? authFetcher;

  /// Speech capture for the read-out comparison.
  final VoiceLockSpeech? speech;

  /// Opens the target page after verification passes.
  final Future<bool> Function(String url)? onOpenUrl;

  /// Whether the mic auto-starts after 授权 (false in tests).
  final bool autoStartVoice;

  @override
  State<PortPage> createState() => _PortPageState();
}

enum _PortPhase { idle, fetching, awaitingVoice, verifying, passed, failed }

class _PortPageState extends State<PortPage> {
  late final VoiceLockSpeech _speech =
      widget.speech ?? const PlatformVoiceLockSpeech();
  final _codeController = TextEditingController();
  final _codeFocus = FocusNode();

  List<PortAuthTarget> _targets = const [];
  PortAuthTarget? _selected;
  bool _targetsLoading = true;
  String? _targetsError;

  _PortPhase _phase = _PortPhase.idle;
  String? _reason;
  List<String> _authenticators = const [];
  String? _smsContent;
  String? _heardText;
  String? _jumpUrl;

  @override
  void initState() {
    super.initState();
    _loadTargets();
  }

  @override
  void dispose() {
    _codeController.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _loadTargets() async {
    final loader = widget.targetsLoader;
    if (loader == null) {
      setState(() {
        _targetsLoading = false;
        _targetsError = '授权目标列表尚未接入后端（没有可授权的目标）';
      });
      return;
    }
    try {
      final list = await loader();
      if (!mounted) return;
      setState(() {
        _targets = list;
        _targetsLoading = false;
        _targetsError = list.isEmpty ? '没有可授权的目标' : null;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _targetsLoading = false;
        _targetsError = '授权目标读取失败：$e';
      });
    }
  }

  Future<PortAuthFetchResult> _fetchAuthenticators(
    PortAuthTarget target,
  ) async {
    final fetcher = widget.authFetcher;
    if (fetcher == null) {
      return const PortAuthFetchResult(
        ok: false,
        authenticators: [],
        message: '浏览器认证器抓取能力尚未接入后端（没有可显示的二次认证信息）',
      );
    }
    try {
      return await fetcher(target);
    } on Object catch (e) {
      return PortAuthFetchResult(
        ok: false,
        authenticators: const [],
        message: '浏览器认证器抓取失败：$e',
      );
    }
  }

  Future<void> _authorize() async {
    final target = _selected;
    if (target == null) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = '请先选择要授权的目标';
      });
      return;
    }
    setState(() {
      _phase = _PortPhase.fetching;
      _reason = null;
      _authenticators = const [];
      _smsContent = null;
      _heardText = null;
      _jumpUrl = null;
    });

    // 1) Auto-fetch registered browser authenticator 2FA info.
    final fetched = await _fetchAuthenticators(target);
    if (!mounted) return;
    if (!fetched.ok) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = fetched.message.isEmpty ? '浏览器认证器抓取失败' : fetched.message;
      });
      return;
    }
    setState(() => _authenticators = fetched.authenticators);

    // 2) Apple SMS auto-pops and is shown; keyboard auto-opens; mic auto-starts.
    setState(() {
      _phase = _PortPhase.awaitingVoice;
      _smsContent = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _codeFocus.requestFocus();
    });
    if (!widget.autoStartVoice) return;
    await _listenAndCompare();
  }

  Future<void> _listenAndCompare() async {
    if (_phase != _PortPhase.awaitingVoice) return;
    setState(() => _phase = _PortPhase.verifying);
    SpokenAttempt attempt;
    try {
      attempt = await _speech.capture();
    } on Object catch (e) {
      attempt = SpokenAttempt(sttAvailable: false, message: '语音识别失败：$e');
    }
    if (!mounted) return;
    if (!attempt.sttAvailable) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = attempt.message.isEmpty ? '此平台无法识别语音' : attempt.message;
      });
      return;
    }
    final heard = attempt.transcript?.trim() ?? '';
    setState(() => _heardText = heard);
    if (heard.isEmpty) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = '没有听清，请重试';
      });
      return;
    }
    // 3) Compare the read-out text with the 2FA info.
    final expected = _authenticators.join(' ').toLowerCase();
    final code = _codeController.text.trim();
    final matchesInfo = expected.contains(heard.toLowerCase()) ||
        (code.isNotEmpty && heard.contains(code));
    if (!matchesInfo) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = '读出内容「$heard」与二次认证信息不一致';
      });
      return;
    }
    // 4) Passed: auto-jump to the page the 2FA needs to enter.
    final url = _selected?.returnUrl ?? '';
    if (url.isEmpty) {
      setState(() {
        _phase = _PortPhase.failed;
        _reason = '核验通过，但目标没有登记要跳转的页面地址';
      });
      return;
    }
    final Future<bool> Function(String) opener =
        widget.onOpenUrl ??
        (String u) async => openExternalUrl(u);
    bool opened;
    try {
      opened = await opener(url);
    } on Object {
      opened = false;
    }
    if (!mounted) return;
    setState(() {
      _jumpUrl = url;
      _phase = opened ? _PortPhase.passed : _PortPhase.failed;
      _reason = opened ? null : '核验通过，但无法打开跳转页面：$url';
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canAuthorize =
        _selected != null &&
        _phase != _PortPhase.fetching &&
        _phase != _PortPhase.verifying;
    return ListView(
      key: const ValueKey('port-page'),
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        const Text('Port', style: StType.display),
        const SizedBox(height: StSpace.sm),
        const Text('授权 · 二次认证 · 自动跳转', style: StType.caption),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('port-authorize-card'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  key: const ValueKey('port-auth-dropdown'),
                  initialValue: _selected?.id,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '授权目标',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  hint: Text(_targetsLoading ? '加载授权目标…' : '选择要授权的目标'),
                  items: [
                    for (final t in _targets)
                      DropdownMenuItem<String>(
                        key: ValueKey('port-auth-target-${t.id}'),
                        value: t.id,
                        child: Text(t.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _phase == _PortPhase.fetching ||
                          _phase == _PortPhase.verifying
                      ? null
                      : (v) => setState(() {
                          _selected = _targets
                              .where((t) => t.id == v)
                              .cast<PortAuthTarget?>()
                              .firstWhere((_) => true, orElse: () => null);
                        }),
                ),
                if (_targetsError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      _targetsError!,
                      key: const ValueKey('port-targets-error'),
                      style: StType.caption.copyWith(color: scheme.error),
                    ),
                  ),
                const SizedBox(height: StSpace.sm),
                FilledButton(
                  key: const ValueKey('port-authorize-button'),
                  onPressed: canAuthorize ? _authorize : null,
                  child: Text(
                    _phase == _PortPhase.fetching || _phase == _PortPhase.verifying
                        ? '授权中…'
                        : '授权',
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('port-auth-status'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('授权状态', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  switch (_phase) {
                    _PortPhase.idle => '未授权',
                    _PortPhase.fetching => '正在抓取二次认证信息…',
                    _PortPhase.awaitingVoice => '等待语音朗读…',
                    _PortPhase.verifying => '正在比对读出内容…',
                    _PortPhase.passed => '已通过，已跳转',
                    _PortPhase.failed => '失败：${_reason ?? '未知原因'}',
                  },
                  key: const ValueKey('port-auth-status-text'),
                  style: StType.body.copyWith(
                    color: _phase == _PortPhase.failed ? scheme.error : null,
                  ),
                ),
                if (_reason != null && _phase == _PortPhase.failed)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      '具体原因：$_reason',
                      key: const ValueKey('port-auth-reason'),
                      style: StType.caption.copyWith(color: scheme.error),
                    ),
                  ),
                if (_jumpUrl != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      '跳转页面：$_jumpUrl',
                      key: const ValueKey('port-jump-url'),
                      style: StType.caption,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('port-authenticators-card'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('二次认证信息（浏览器认证器）', style: StType.title),
                const SizedBox(height: StSpace.sm),
                if (_authenticators.isEmpty)
                  const Text(
                    '尚未抓取',
                    key: ValueKey('port-authenticators-empty'),
                    style: StType.caption,
                  )
                else
                  for (final a in _authenticators)
                    Text(a, style: StType.body),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('port-sms-card'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('苹果短信（自动弹出）', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  _smsContent ?? '尚未收到短信',
                  key: const ValueKey('port-sms-content'),
                  style: StType.body,
                ),
                const SizedBox(height: StSpace.sm),
                TextField(
                  key: const ValueKey('port-auth-code-field'),
                  controller: _codeController,
                  focusNode: _codeFocus,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '验证码（键盘自动弹出）',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                Text(
                  _heardText == null ? '读出内容：尚未朗读' : '读出内容：$_heardText',
                  key: const ValueKey('port-heard-text'),
                  style: StType.body,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
