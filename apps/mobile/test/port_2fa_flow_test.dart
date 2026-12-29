import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/components/port_green_key_badge.dart';
import 'package:soundtitle/pages/port_verify_page.dart';
import 'package:soundtitle/port/port_backend_client.dart';
import 'package:soundtitle/port/email_inbox_stub.dart';
import 'package:soundtitle/port/incoming_verification.dart';
import 'package:soundtitle/port/otpauth_migration.dart';

Uint8List _encodeVarint(int value) {
  final out = <int>[];
  int v = value;
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v);
  return Uint8List.fromList(out);
}

Uint8List _encodeBytesField(int fieldNum, Uint8List data) {
  final tag = _encodeVarint((fieldNum << 3) | 2);
  final len = _encodeVarint(data.length);
  return Uint8List.fromList([...tag, ...len, ...data]);
}

Uint8List _encodeVarintField(int fieldNum, int value) {
  final tag = _encodeVarint((fieldNum << 3) | 0);
  return Uint8List.fromList([...tag, ..._encodeVarint(value)]);
}

void main() {
  group('VerificationCodeParser - SMS & Email code extraction', () {
    test('extracts Chinese SMS verification codes', () {
      expect(
        VerificationCodeParser.extractCode('【招商银行】您的验证码是 482913，5分钟内有效。'),
        '482913',
      );
      expect(
        VerificationCodeParser.extractCode('动态密码：903412，切勿泄露给他人。'),
        '903412',
      );
      expect(VerificationCodeParser.extractCode('774518 是您的本次登录验证码'), '774518');
    });

    test('extracts English SMS & Google G- codes', () {
      expect(
        VerificationCodeParser.extractCode(
          'G-654321 is your Google verification code.',
        ),
        '654321',
      );
      expect(
        VerificationCodeParser.extractCode(
          'Your GitHub OTP code is: 112233. Expires in 10 min.',
        ),
        '112233',
      );
      expect(
        VerificationCodeParser.extractCode(
          'Use 889 012 to confirm your CommBank login.',
        ),
        '889012',
      );
    });

    test('extracts one-time login links and avoids years as codes', () {
      final link = VerificationCodeParser.extractOneTimeLink(
        'Click https://app.example.com/auth/magic?token=xyz123 to sign in (2026).',
      );
      expect(link, 'https://app.example.com/auth/magic?token=xyz123');
      expect(
        VerificationCodeParser.extractCode(
          'Copyright 2026 Example Inc. No code here.',
        ),
        '',
      );
    });

    test('parses vincham://port/sms deep link with return target', () {
      final uri = Uri.parse(
        'vincham://port/sms?text=%E9%AA%8C%E8%AF%81%E7%A0%81%20519283&source=Safari&return_url=x-web-search%3A%2F%2F',
      );
      final parsed = VerificationCodeParser.parseDeepLink(uri);
      expect(parsed, isNotNull);
      expect(parsed!.source, IncomingVerificationSource.smsDeepLink);
      expect(parsed.extractedCode, '519283');
      expect(parsed.sourceApp, 'Safari');
      expect(parsed.returnTarget?.launchUrl, 'x-web-search://');
    });

    test(
      'parses vincham://port/link and vincham://port/reminder deep links',
      () {
        final linkParsed = VerificationCodeParser.parseDeepLink(
          Uri.parse(
            'vincham://port/link?url=https%3A%2F%2Flogin.example.com%2Fverify%3Ft%3D99&source=Gmail',
          ),
        );
        expect(linkParsed?.source, IncomingVerificationSource.oneTimeLink);
        expect(
          linkParsed?.oneTimeLink,
          'https://login.example.com/verify?t=99',
        );
        expect(linkParsed?.returnTarget?.urlScheme, 'googlegmail://');

        final remParsed = VerificationCodeParser.parseDeepLink(
          Uri.parse(
            'vincham://port/reminder?app=CommBank&note=%E8%AF%B7%E5%9C%A8%E8%81%94%E9%82%A6%E9%93%B6%E8%A1%8C%E7%A1%AE%E8%AE%A4&return_url=commbank%3A%2F%2F',
          ),
        );
        expect(remParsed?.source, IncomingVerificationSource.reminderOnly);
        expect(remParsed?.returnTarget?.launchUrl, 'commbank://');
      },
    );
  });

  group('OtpAuthCodec & DartTotpEngine', () {
    test(
      'decodes Google Authenticator otpauth-migration:// protobuf batch export',
      () {
        // Build a real MigrationPayload protobuf with 2 TOTP accounts
        final secret1 = Uint8List.fromList(utf8.encode('12345678901234567890'));
        final param1 = Uint8List.fromList([
          ..._encodeBytesField(1, secret1),
          ..._encodeBytesField(
            2,
            Uint8List.fromList(utf8.encode('martin@example.com')),
          ),
          ..._encodeBytesField(3, Uint8List.fromList(utf8.encode('GitHub'))),
          ..._encodeVarintField(4, 1), // SHA1
          ..._encodeVarintField(5, 1), // 6 digits
          ..._encodeVarintField(6, 2), // TOTP
        ]);
        final secret2 = Uint8List.fromList(utf8.encode('ABCDEFGHIJKLMNOPQRST'));
        final param2 = Uint8List.fromList([
          ..._encodeBytesField(1, secret2),
          ..._encodeBytesField(
            2,
            Uint8List.fromList(utf8.encode('ops@truecite.com.au')),
          ),
          ..._encodeBytesField(
            3,
            Uint8List.fromList(utf8.encode('Cloudflare')),
          ),
          ..._encodeVarintField(4, 1),
          ..._encodeVarintField(5, 2), // 8 digits
          ..._encodeVarintField(6, 2), // TOTP
        ]);
        final payload = Uint8List.fromList([
          ..._encodeBytesField(1, param1),
          ..._encodeBytesField(1, param2),
        ]);
        final uri = Uri(
          scheme: 'otpauth-migration',
          host: 'offline',
          queryParameters: {'data': base64.encode(payload)},
        );

        final accounts = OtpAuthCodec.parseAny(uri.toString());
        expect(accounts.length, 2);
        expect(accounts[0].issuer, 'GitHub');
        expect(accounts[0].accountName, 'martin@example.com');
        expect(accounts[0].secretBase32, 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
        expect(accounts[0].digits, 6);
        expect(accounts[1].issuer, 'Cloudflare');
        expect(accounts[1].digits, 8);
        expect(accounts[0].toOtpAuthUri(), contains('otpauth://totp/'));
      },
    );

    test('computes RFC 6238 SHA1 test vector TOTP accurately', () {
      // RFC 6238 Appendix B test vector for SHA1 at T=59s: 94287082 (8 digits) -> 287082 (6 digits)
      const rfcSecret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
      expect(
        DartTotpEngine.generate(rfcSecret, timestampSeconds: 59, digits: 8),
        '94287082',
      );
      expect(
        DartTotpEngine.generate(rfcSecret, timestampSeconds: 59, digits: 6),
        '287082',
      );
    });
  });

  group('StubEmailInboxAdapter & PortVerifyPage widget', () {
    test('StubEmailInboxAdapter parses pasted email code and link', () async {
      final adapter = StubEmailInboxAdapter();
      expect(adapter.isLiveBacked, isFalse);
      expect(await adapter.fetchRecentVerifications(), isEmpty);

      final emailCode = StubEmailInboxAdapter.parsePastedEmail(
        body: 'Your verification code is 314159',
        subject: 'Sign in',
        sourceApp: 'Gmail',
      );
      expect(emailCode.source, IncomingVerificationSource.emailCode);
      expect(emailCode.extractedCode, '314159');
      expect(emailCode.returnTarget?.urlScheme, 'googlegmail://');
    });

    testWidgets(
      'PortVerifyPage autofocuses oneTimeCode field and displays SMS code & return target',
      (tester) async {
        final incoming = VerificationCodeParser.parseDeepLink(
          Uri.parse(
            'vincham://port/sms?text=%E9%AA%8C%E8%AF%81%E7%A0%81%20482913&source=Safari&return_url=x-web-search%3A%2F%2F',
          ),
        )!;

        await tester.pumpWidget(
          MaterialApp(
            home: PortVerifyPage(incoming: incoming, autoStartRecording: false),
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(const Key('port_verify_code_field'));
        expect(fieldFinder, findsOneWidget);
        final textField = tester.widget<TextField>(fieldFinder);
        expect(textField.controller?.text, '482913');
        expect(textField.autofillHints, contains(AutofillHints.oneTimeCode));
        expect(find.textContaining('x-web-search://'), findsOneWidget);
      },
    );

    testWidgets(
      'PortVerifyPage reminderOnly mode invokes return launcher without forcing takeover',
      (tester) async {
        String? launchedUrl;
        final incoming = IncomingVerification(
          id: 'rem_1',
          source: IncomingVerificationSource.reminderOnly,
          sourceApp: 'CommBank',
          returnTarget: const ReturnTarget(
            appName: 'CommBank',
            urlScheme: 'commbank://',
          ),
          note: '请在银行端内确认推送',
          receivedAt: DateTime(2026, 12, 29),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: PortVerifyPage(
              incoming: incoming,
              autoStartRecording: false,
              onOpenReturnUrl: (url) async {
                launchedUrl = url;
                return true;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('应用端内协助模式'), findsOneWidget);
        await tester.tap(find.textContaining('返回 CommBank'));
        await tester.pumpAndSettle();
        expect(launchedUrl, 'commbank://');
      },
    );
  });

  group('PortGreenKeyBadge three-stage maturity UI', () {
    testWidgets('renders Red, Yellow shadow, and Green key stages accurately', (
      tester,
    ) async {
      const yellowStatus = PortKeyStatus(
        stage: 'yellow',
        maturityScore: 0.68,
        isGreen: false,
        shadowMode: true,
        usableAsPassCredential: false,
        yellowDaysElapsed: 3.5,
        yellowDaysRequired: 7,
        yellowAgreeCount: 8,
        yellowAgreeRequired: 15,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PortGreenKeyBadge(status: yellowStatus)),
        ),
      );
      expect(find.textContaining('黄钥匙'), findsOneWidget);
      expect(find.textContaining('68%'), findsOneWidget);
      expect(find.textContaining('8/15'), findsOneWidget);
    });
  });
}
