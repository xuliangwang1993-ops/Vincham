import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../components/vincham_four_state_lamp.dart';
import '../components/st_card.dart';
import '../design/soundtitle_tokens.dart';
import '../platform/trusted_capture_channel.dart';
import '../platform/url_opener.dart';
import '../services/vincham_voice_api.dart';

/// Account identity resolved from account.soundtitle.org after email sign-in.
class AccountSession {
  const AccountSession({required this.subject, this.email});

  final String subject;
  final String? email;
}

/// Signs in with the SoundTitle public account portal (email one-time code).
///
/// The portal session is a HttpOnly + SameSite cookie owned by the WebView.
/// We only read `subject`/`email` from the session endpoint after the portal
/// reports `authenticated: true`; no password or token is stored in the app.
class AccountLoginPage extends StatefulWidget {
  const AccountLoginPage({
    super.key,
    this.onSignedIn,
    this.showVoiceWorkbench = true,
  });

  final Future<void> Function(AccountSession session)? onSignedIn;

  /// When true (default), signing in keeps the page open to show the voice
  /// workbench until the user taps "完成并返回". Pass false for legacy pop.
  final bool showVoiceWorkbench;

  @override
  State<AccountLoginPage> createState() => _AccountLoginPageState();
}

class _AccountLoginPageState extends State<AccountLoginPage> {
  static const String _portalOrigin = 'https://account.soundtitle.org';
  static const String _registerUrl = '$_portalOrigin/register/';

  late final WebViewController _controller;
  bool _checking = false;
  bool _signedIn = false;
  AccountSession? _sessionForPop;
  bool _busy = false;
  int _roundNumber = 1;
  String? _error;
  String? _workbenchNote;
  Map<String, dynamic>? _voiceState;
  Map<String, dynamic>? _issuedToken;

  bool get _supportsEmbeddedWebView =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  void initState() {
    super.initState();
    // webview_flutter has no web/Windows/Linux implementation; constructing a
    // controller on those platforms throws and leaves a blank page.
    if (!_supportsEmbeddedWebView) return;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(onPageFinished: (_) => _checkSession()),
      )
      ..loadRequest(Uri.parse(_registerUrl));
  }

  Future<void> _checkSession() async {
    if (_checking) return;
    _checking = true;
    try {
      // runJavaScriptReturningResult does not await promises, so kick the
      // fetch off into a global and poll that instead of returning the promise.
      final body = await _fetchSession();
      if (body is Map && body['authenticated'] == true) {
        final account = body['account'];
        final subject = account is Map ? account['subject'] : null;
        if (subject is String && subject.isNotEmpty) {
          final identities = body['identities'];
          String? email;
          if (identities is List && identities.isNotEmpty) {
            final first = identities.first;
            if (first is Map && first['email_normalized'] is String) {
              email = first['email_normalized'] as String;
            }
          }
          final session = AccountSession(subject: subject, email: email);
          await widget.onSignedIn?.call(session);
          if (!mounted) return;
          if (!widget.showVoiceWorkbench) {
            Navigator.of(context).pop(session);
            return;
          }
          setState(() {
            _signedIn = true;
            _sessionForPop = session;
          });
          await _refreshVoiceState();
          return;
        }
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '会话检查失败：$error');
    } finally {
      _checking = false;
    }
  }



  /// Fetches `/api/public/session` inside the WebView and waits for the
  /// promise to settle by polling a global. Returns null when unavailable.
  Future<Object?> _fetchSession() async {
    const token = '__soundtitle_session_probe';
    await _controller.runJavaScript(
      "window.$token={done:false,text:''};"
      "fetch('/api/public/session',{credentials:'include',"
      "headers:{Accept:'application/json'}})"
      ".then(r=>r.text()).then(t=>{window.$token={done:true,text:t}})"
      ".catch(()=>{window.$token={done:true,text:''}});",
    );
    for (var i = 0; i < 25; i++) {
      final raw = await _controller.runJavaScriptReturningResult(
        "JSON.stringify(window.$token||{done:false,text:''})",
      );
      final decoded = _decodeJs(raw);
      Map<String, dynamic>? probe;
      try {
        final parsed = jsonDecode(decoded);
        if (parsed is Map) probe = Map<String, dynamic>.from(parsed);
      } on Object {
        probe = null;
      }
      if (probe != null && probe['done'] == true) {
        final text = (probe['text'] as String?)?.trim() ?? '';
        if (text.isEmpty) return null;
        try {
          return jsonDecode(text);
        } on Object {
          return null;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return null;
  }

  /// Evaluates a JS expression that resolves to a JSON string (or plain string)
  /// inside the portal WebView so HttpOnly session cookies are included.
  Future<dynamic> _runPortalJs(String expression) async {
    final raw = await _controller.runJavaScriptReturningResult(expression);
    final text = _decodeJs(raw).trim();
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } on Object {
      return text;
    }
  }

  Map<String, dynamic>? _extractState(dynamic decoded) {
    if (decoded is Map && decoded['state'] is Map) {
      return Map<String, dynamic>.from(decoded['state'] as Map);
    }
    if (decoded is Map && decoded['result'] is Map) {
      final inner = decoded['result'] as Map;
      if (inner['state'] is Map) {
        return Map<String, dynamic>.from(inner['state'] as Map);
      }
    }
    return null;
  }

  Future<void> _refreshVoiceState() async {
    try {
      final decoded = await _runPortalJs(
        "fetch('/api/aug/state',{credentials:'include',headers:{Accept:'application/json'}})"
        '.then(r=>r.text()).catch(e=>"")',
      );
      final state = _extractState(decoded);
      if (!mounted) return;
      setState(() {
        _voiceState = state;
        if (state == null) {
          _workbenchNote = '未登录/未接通（后端 /api/aug/state 未返回有效状态）';
        }
      });
    } on Object catch (error) {
      if (mounted) setState(() => _workbenchNote = '状态刷新失败：$error');
    }
  }

  /// Preferred path: page-exposed JS bridge; fallback: native trusted capture
  /// bridge POSTed to same-origin `/api/aug/ingest` via WebView fetch.
  Future<void> _sampleRound() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _workbenchNote = '采音中…';
    });
    try {
      final webResult = await _runPortalJs(
        "(window.VinChamVoicePage && typeof window.VinChamVoicePage.sampleRound === 'function')"
        " ? Promise.resolve(window.VinChamVoicePage.sampleRound()).then(v=>JSON.stringify({web:true,result:v})).catch(e=>JSON.stringify({web:true,error:String(e)}))"
        ' : Promise.resolve(JSON.stringify({fallback:true}))',
      );
      if (webResult is Map && webResult['web'] == true) {
        if (webResult['error'] != null) {
          if (mounted) {
            setState(() {
              _workbenchNote = '网页采音失败：${webResult['error']}';
              _busy = false;
            });
          }
          return;
        }
        final state = _extractState(webResult['result']);
        if (mounted) {
          setState(() {
            if (state != null) _voiceState = state;
            _workbenchNote = state != null ? '网页采音已入库' : '网页采音已返回（未含最新状态）';
            _busy = false;
          });
        }
        if (state == null) await _refreshVoiceState();
        return;
      }

      // Fallback: native trusted capture bridge -> same-origin /api/aug/ingest.
      final outcome = await TrustedCaptureChannel.captureEnrollmentRound(
        phraseId: 'soundtitle-enroll-v1',
        roundNumber: _roundNumber,
      );
      _roundNumber += 1;
      final sample = outcome.sample;
      if (!outcome.ok || sample == null) {
        if (mounted) {
          setState(() {
            _workbenchNote = '原生采音不可用/未通过：${outcome.code} ${outcome.message}';
            _busy = false;
          });
        }
        return;
      }
      if (!sample.vadResult.passed) {
        if (mounted) {
          setState(() {
            _workbenchNote = 'VAD 未通过（voiced_ratio=${sample.vadResult.voicedRatio.toStringAsFixed(2)}），未提交入库';
            _busy = false;
          });
        }
        return;
      }
      final bodyJson = jsonEncode(VinChamVoiceApi.sampleToIngestBody(sample));
      final js =
          "fetch('/api/aug/ingest',{method:'POST',credentials:'include',"
          "headers:{'Content-Type':'application/json'},body:${jsonEncode(bodyJson)}})"
          '.then(async r=>({status:r.status,text:await r.text()}))'
          '.then(x=>x.text).catch(e=>"")';
      final decoded = await _runPortalJs(js);
      final state = _extractState(decoded);
      if (!mounted) return;
      setState(() {
        if (state != null) _voiceState = state;
        _workbenchNote = state != null
            ? '原生样本已提交（服务端状态已刷新）'
            : '采音入库未成功：${decoded is String && decoded.isNotEmpty ? decoded : '后端未返回 state'}';
        _busy = false;
      });
      if (state == null) await _refreshVoiceState();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _workbenchNote = '采音异常：$error';
          _busy = false;
        });
      }
    }
  }

  /// Issues a short-lived verification token via same-origin `/api/aug/token/issue`
  /// (or `window.VinChamVoicePage.issueToken` when exposed). Token is never logged.
  Future<void> _issueToken() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _workbenchNote = '正在请求系统锁屏验证令牌…';
    });
    try {
      final decoded = await _runPortalJs(
        "(window.VinChamVoicePage && typeof window.VinChamVoicePage.issueToken === 'function')"
        " ? Promise.resolve(window.VinChamVoicePage.issueToken()).then(v=>JSON.stringify(v)).catch(e=>JSON.stringify({ok:false,error:String(e)}))"
        " : fetch('/api/aug/token/issue',{method:'POST',credentials:'include',headers:{'Content-Type':'application/json'},body:'{}'}).then(r=>r.text()).catch(e=>'')",
      );
      final map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
      final state = _extractState(map);
      if (!mounted) return;
      setState(() {
        if (state != null) _voiceState = state;
        _busy = false;
        if (map['ok'] == true && map['token'] is String) {
          _issuedToken = map;
          _workbenchNote = '令牌已签发';
        } else {
          _issuedToken = null;
          final hint = map['message'] ?? map['error'] ?? '需先完成系统锁屏验证';
          _workbenchNote = '领令牌未完成：$hint（也可在下方网页内点系统锁屏验证）';
        }
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _workbenchNote = '领令牌异常：$error';
        });
      }
    }
  }

  Widget _buildWorkbench() {
    final issued = _issuedToken;
    final ttl = issued?['ttl_seconds'];
    return Material(
      color: StColors.card,
      child: Padding(
        padding: const EdgeInsets.all(StSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            VinChamFourStateLamp(
              state: _voiceState,
              message: _signedIn ? (_workbenchNote ?? '已登录账户站') : null,
            ),
            if (issued != null)
              Padding(
                padding: const EdgeInsets.only(bottom: StSpace.xs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'jti: ${issued['jti'] ?? '-'} · 有效 ${ttl ?? '-'} 秒',
                      style: StType.caption,
                    ),
                    SelectableText(
                      'token（勿分享）: ${issued['token']}',
                      style: StType.caption,
                    ),
                  ],
                ),
              ),
            Wrap(
              spacing: StSpace.sm,
              runSpacing: StSpace.xs,
              children: [
                FilledButton(
                  onPressed: _busy ? null : _sampleRound,
                  child: Text(_busy ? '处理中…' : '输音码采样'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _issueToken,
                  child: const Text('系统锁屏领令牌'),
                ),
                OutlinedButton(
                  onPressed: () =>
                      Navigator.of(context).pop(_sessionForPop),
                  child: const Text('完成并返回'),
                ),
              ],
            ),
            const Text(
              '也可在下方网页内点系统锁屏验证。',
              style: StType.caption,
            ),
          ],
        ),
      ),
    );
  }

  String _decodeJs(Object? raw) {
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
        try {
          return jsonDecode(trimmed) as String;
        } on Object {
          return trimmed;
        }
      }
      return trimmed;
    }
    return raw?.toString() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    if (!_supportsEmbeddedWebView) {
      return Scaffold(
        body: ListView(
          padding: const EdgeInsets.fromLTRB(StSpace.page, 10, StSpace.page, 28),
          children: [
            const Text('SoundTitle 账号', style: StType.display),
            const SizedBox(height: 6),
            const Text('账号登录与设备身份', style: StType.subtitle),
            const SizedBox(height: 18),
            StCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              Text(
                kIsWeb
                    ? '网页版暂不支持账号登录：登录页依赖应用内 WebView，浏览器中不可用。请在 Android / iOS 应用中登录。'
                    : 'Windows 桌面版暂不支持应用内 WebView 登录，请点击下方按钮在系统浏览器中完成 SoundTitle 账号登录；Port 验证码核验可直接在「Port 核验」页使用会话口令登录。',
                style: StType.body,
              ),
                  if (!kIsWeb) ...[
                    const SizedBox(height: StSpace.md),
                    FilledButton(
                      onPressed: () => openExternalUrl(_registerUrl),
                      child: const Text('在系统浏览器中打开登录页'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              StSpace.page,
              10,
              StSpace.page,
              6,
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('SoundTitle 账号', style: StType.display),
                SizedBox(height: 4),
                Text('账号登录与设备身份', style: StType.subtitle),
              ],
            ),
          ),
          if (_signedIn) ConstrainedBox(constraints: const BoxConstraints(maxHeight: 320), child: SingleChildScrollView(child: _buildWorkbench())),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: StSpace.page, vertical: 8),
            child: Text(
              _error ?? '使用 SoundTitle 账号登录（邮箱一次性验证码）。登录后返回即可。',
              style: StType.caption.copyWith(
                color: _error == null
                    ? StColors.mutedForeground
                    : StColors.warning,
              ),
            ),
          ),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}
