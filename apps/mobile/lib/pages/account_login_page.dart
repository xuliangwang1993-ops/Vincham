import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../design/soundtitle_tokens.dart';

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
  const AccountLoginPage({super.key, this.onSignedIn});

  final Future<void> Function(AccountSession session)? onSignedIn;

  @override
  State<AccountLoginPage> createState() => _AccountLoginPageState();
}

class _AccountLoginPageState extends State<AccountLoginPage> {
  static const String _portalOrigin = 'https://account.soundtitle.org';
  static const String _registerUrl = '$_portalOrigin/register/';

  late final WebViewController _controller;
  bool _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // webview_flutter has no browser implementation; constructing a
    // controller on the web throws and leaves a blank page.
    if (kIsWeb) return;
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
      final raw = await _controller.runJavaScriptReturningResult(
        "fetch('/api/public/session',{credentials:'include',headers:{Accept:'application/json'}})"
        '.then(r=>r.text()).catch(e=>"")',
      );
      final text = _decodeJs(raw);
      final body = jsonDecode(text);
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
          Navigator.of(context).pop(session);
          return;
        }
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '会话检查失败：$error');
    } finally {
      _checking = false;
    }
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
    if (kIsWeb) {
      return Scaffold(
        appBar: AppBar(title: const Text('SoundTitle 账号', style: StType.title)),
        body: const Padding(
          padding: EdgeInsets.all(StSpace.md),
          child: Text(
            '网页版暂不支持账号登录：登录页依赖应用内 WebView，浏览器中不可用。请在 Android / iOS 应用中登录。',
            style: StType.body,
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('SoundTitle 账号', style: StType.title)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(StSpace.md),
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
