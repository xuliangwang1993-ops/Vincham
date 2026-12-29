/// Unified incoming 2FA verification model for Vincham Port.
///
/// Design principle: every 2FA method Port cannot compute or read directly is
/// pulled back into Port through a pluggable [IncomingVerificationSource] and
/// lands on the same verify-and-fill-back screen, carrying a [ReturnTarget] so
/// Port can return to the original app after verification.
enum IncomingVerificationSource {
  smsDeepLink,
  ocrScreenshot,
  ocrCamera,
  voiceReadout,
  emailCode,
  oneTimeLink,
  totpVault,
  reminderOnly,
}

extension IncomingVerificationSourceX on IncomingVerificationSource {
  String get apiKey => switch (this) {
    IncomingVerificationSource.smsDeepLink => 'sms_deeplink',
    IncomingVerificationSource.ocrScreenshot => 'ocr_screenshot',
    IncomingVerificationSource.ocrCamera => 'ocr_camera',
    IncomingVerificationSource.voiceReadout => 'voice_readout',
    IncomingVerificationSource.emailCode => 'email',
    IncomingVerificationSource.oneTimeLink => 'one_time_link',
    IncomingVerificationSource.totpVault => 'totp',
    IncomingVerificationSource.reminderOnly => 'reminder',
  };

  String get displayName => switch (this) {
    IncomingVerificationSource.smsDeepLink => '短信快捷指令',
    IncomingVerificationSource.ocrScreenshot => '截图识别 (OCR)',
    IncomingVerificationSource.ocrCamera => '相机识别 (OCR)',
    IncomingVerificationSource.voiceReadout => '语音口播/硬件令牌',
    IncomingVerificationSource.emailCode => '邮件验证码',
    IncomingVerificationSource.oneTimeLink => '一次性登录链接',
    IncomingVerificationSource.totpVault => 'Port TOTP 保险库',
    IncomingVerificationSource.reminderOnly => '推送/通行密钥/银行端内协助',
  };

  bool get isReminderOnly => this == IncomingVerificationSource.reminderOnly;
}

class ReturnTarget {
  const ReturnTarget({
    required this.appName,
    this.urlScheme = '',
    this.universalLink = '',
  });

  final String appName;
  final String urlScheme;
  final String universalLink;

  /// Best launchable URL for returning to the originating app.
  String get launchUrl => urlScheme.isNotEmpty ? urlScheme : universalLink;

  bool get canLaunch => launchUrl.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ReturnTarget &&
      other.appName == appName &&
      other.urlScheme == urlScheme &&
      other.universalLink == universalLink;

  @override
  int get hashCode => Object.hash(appName, urlScheme, universalLink);
}

class KnownReturnTargets {
  static const List<ReturnTarget> defaults = [
    ReturnTarget(appName: 'Safari 浏览器', urlScheme: 'x-web-search://'),
    ReturnTarget(appName: 'Chrome', urlScheme: 'googlechrome://'),
    ReturnTarget(appName: 'Gmail', urlScheme: 'googlegmail://'),
    ReturnTarget(appName: 'Apple 邮件', urlScheme: 'message://'),
    ReturnTarget(appName: 'Outlook', urlScheme: 'ms-outlook://'),
    ReturnTarget(appName: 'WhatsApp', urlScheme: 'whatsapp://'),
    ReturnTarget(appName: 'Telegram', urlScheme: 'tg://'),
    ReturnTarget(appName: 'Slack', urlScheme: 'slack://'),
    ReturnTarget(appName: 'CommBank (联邦银行)', urlScheme: 'commbank://'),
    ReturnTarget(appName: 'NAB', urlScheme: 'nab://'),
    ReturnTarget(appName: 'Westpac', urlScheme: 'westpac://'),
    ReturnTarget(appName: 'ANZ', urlScheme: 'anz://'),
    ReturnTarget(
      appName: 'GitHub',
      urlScheme: 'github://',
      universalLink: 'https://github.com',
    ),
    ReturnTarget(appName: 'X (Twitter)', urlScheme: 'twitter://'),
  ];

  static ReturnTarget? matchByName(String? name) {
    if (name == null || name.trim().isEmpty) return null;
    final needle = name.trim().toLowerCase();
    for (final t in defaults) {
      if (t.appName.toLowerCase().contains(needle) ||
          t.urlScheme.toLowerCase().startsWith('$needle:')) {
        return t;
      }
    }
    return ReturnTarget(appName: name.trim());
  }
}

class IncomingVerification {
  const IncomingVerification({
    required this.id,
    required this.source,
    this.rawText = '',
    this.extractedCode = '',
    this.oneTimeLink = '',
    this.sourceApp = '',
    this.returnTarget,
    this.note = '',
    required this.receivedAt,
  });

  final String id;
  final IncomingVerificationSource source;
  final String rawText;
  final String extractedCode;
  final String oneTimeLink;
  final String sourceApp;
  final ReturnTarget? returnTarget;
  final String note;
  final DateTime receivedAt;

  String get effectivePayload =>
      oneTimeLink.isNotEmpty ? oneTimeLink : extractedCode;

  IncomingVerification copyWith({
    IncomingVerificationSource? source,
    String? rawText,
    String? extractedCode,
    String? oneTimeLink,
    String? sourceApp,
    ReturnTarget? returnTarget,
    String? note,
  }) => IncomingVerification(
    id: id,
    source: source ?? this.source,
    rawText: rawText ?? this.rawText,
    extractedCode: extractedCode ?? this.extractedCode,
    oneTimeLink: oneTimeLink ?? this.oneTimeLink,
    sourceApp: sourceApp ?? this.sourceApp,
    returnTarget: returnTarget ?? this.returnTarget,
    note: note ?? this.note,
    receivedAt: receivedAt,
  );
}

class VerificationCodeParser {
  static final RegExp _zhKeywordBefore = RegExp(
    r'(?:验证码|校验码|动态码|动态密码|安全码|口令|确认码|登录码)[^\dA-Za-z]{0,12}(\d{4,8})',
    caseSensitive: false,
  );

  static final RegExp _zhKeywordAfter = RegExp(
    r'(\d{4,8})[^\d]{0,10}(?:是您的|为您的|为本次)?(?:验证码|校验码|动态码|安全码)',
    caseSensitive: false,
  );

  static final RegExp _enKeywordBefore = RegExp(
    r'(?:verification\s*code|security\s*code|passcode|one[- ]time\s*(?:code|password)|otp|2fa\s*code|code|pin)\s*(?:is|:|=|-)?\s*(?:G-)?(\d{4,8})\b',
    caseSensitive: false,
  );

  static final RegExp _googlePrefix = RegExp(r'\bG-(\d{6})\b');

  static final RegExp _enKeywordAfter = RegExp(
    r'\b(\d{4,8})\s+is\s+your\s+(?:[\w-]+\s+){0,3}(?:code|otp|pin|passcode)',
    caseSensitive: false,
  );

  static final RegExp _spacedSixDigit = RegExp(r'\b(\d{3})[\s-](\d{3})\b');
  static final RegExp _standaloneDigits = RegExp(r'(?<!\d)(\d{4,8})(?!\d)');
  static final RegExp _urlRegex = RegExp(
    r'https?://[^\s<>"]+',
    caseSensitive: false,
  );

  /// Extracts a 4-8 digit verification code from Chinese or English SMS/email/OCR text.
  static String extractCode(String text) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return '';

    for (final rx in [
      _googlePrefix,
      _zhKeywordBefore,
      _zhKeywordAfter,
      _enKeywordBefore,
      _enKeywordAfter,
    ]) {
      final m = rx.firstMatch(cleaned);
      if (m != null && m.group(1) != null) {
        return m.group(1)!;
      }
    }

    final spaced = _spacedSixDigit.firstMatch(cleaned);
    if (spaced != null) {
      return '${spaced.group(1)}${spaced.group(2)}';
    }

    final candidates = <String>[];
    for (final m in _standaloneDigits.allMatches(cleaned)) {
      final val = m.group(1)!;
      if (val.length == 4 && (val.startsWith('19') || val.startsWith('20'))) {
        continue;
      }
      candidates.add(val);
    }
    if (candidates.isEmpty) return '';
    final six = candidates.where((c) => c.length == 6).toList();
    return six.isNotEmpty ? six.first : candidates.first;
  }

  /// Extracts a one-time login/verification URL from text.
  static String extractOneTimeLink(String text) {
    final matches = _urlRegex.allMatches(text).map((m) => m.group(0)!).toList();
    if (matches.isEmpty) return '';
    for (final u in matches) {
      final low = u.toLowerCase();
      if (low.contains('login') ||
          low.contains('verify') ||
          low.contains('magic') ||
          low.contains('auth') ||
          low.contains('token') ||
          low.contains('confirm')) {
        return u.replaceAll(RegExp(r'[),.;]+$'), '');
      }
    }
    return matches.first.replaceAll(RegExp(r'[),.;]+$'), '');
  }

  /// Parses a Vincham Port deep link.
  static IncomingVerification? parseDeepLink(Uri uri) {
    if (uri.scheme.toLowerCase() != 'vincham') return null;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    if (host != 'port' && !path.startsWith('/port')) return null;

    final sub = host == 'port'
        ? path.replaceFirst(RegExp(r'^/+'), '')
        : path.replaceFirst(RegExp(r'^/port/?'), '');

    final qp = uri.queryParameters;
    final text = qp['text'] ?? qp['body'] ?? qp['code'] ?? '';
    final sourceApp = qp['source'] ?? qp['app'] ?? '';
    final returnUrl = qp['return_url'] ?? qp['return'] ?? qp['callback'] ?? '';
    final note = qp['note'] ?? qp['subject'] ?? '';

    ReturnTarget? returnTarget;
    if (returnUrl.isNotEmpty) {
      final isHttp =
          returnUrl.startsWith('http://') || returnUrl.startsWith('https://');
      returnTarget = ReturnTarget(
        appName: sourceApp.isNotEmpty ? sourceApp : '原应用',
        urlScheme: isHttp ? '' : returnUrl,
        universalLink: isHttp ? returnUrl : '',
      );
    } else if (sourceApp.isNotEmpty) {
      returnTarget = KnownReturnTargets.matchByName(sourceApp);
    }

    final now = DateTime.now();
    final id = 'inc_${now.microsecondsSinceEpoch}';

    if (sub.startsWith('email')) {
      final code = extractCode(text);
      final link = extractOneTimeLink(text);
      return IncomingVerification(
        id: id,
        source: link.isNotEmpty && code.isEmpty
            ? IncomingVerificationSource.oneTimeLink
            : IncomingVerificationSource.emailCode,
        rawText: text,
        extractedCode: code,
        oneTimeLink: link,
        sourceApp: sourceApp,
        returnTarget: returnTarget,
        note: note,
        receivedAt: now,
      );
    }

    if (sub.startsWith('link')) {
      final url = (qp['url'] ?? '').isNotEmpty
          ? qp['url']!
          : extractOneTimeLink(text);
      return IncomingVerification(
        id: id,
        source: IncomingVerificationSource.oneTimeLink,
        rawText: text.isNotEmpty ? text : url,
        oneTimeLink: url,
        sourceApp: sourceApp,
        returnTarget: returnTarget,
        note: note,
        receivedAt: now,
      );
    }

    if (sub.startsWith('reminder')) {
      return IncomingVerification(
        id: id,
        source: IncomingVerificationSource.reminderOnly,
        rawText: text,
        extractedCode: extractCode(text),
        sourceApp: sourceApp,
        returnTarget: returnTarget,
        note: note.isNotEmpty ? note : '请在目标应用内完成推送确认 / 硬件密钥验证',
        receivedAt: now,
      );
    }

    return IncomingVerification(
      id: id,
      source: IncomingVerificationSource.smsDeepLink,
      rawText: text,
      extractedCode: extractCode(text),
      oneTimeLink: extractOneTimeLink(text),
      sourceApp: sourceApp,
      returnTarget: returnTarget,
      note: note,
      receivedAt: now,
    );
  }
}
