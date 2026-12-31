import 'package:flutter/services.dart';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/port/port_backend_client.dart';
import 'package:soundtitle/port/port_otp_client.dart';
import 'package:soundtitle/port/port_otp_inbox_card.dart';
import 'package:soundtitle/port/port_session_store.dart';

http.Response _json(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PortOtpClient', () {
    test('pending sends the session and parses sender labels only', () async {
      late http.Request seen;
      final c = PortOtpClient(
        baseUrl: 'https://example.test/port/',
        httpClient: MockClient((req) async {
          seen = req;
          return _json({
            'ok': true,
            'count': 1,
            'locked': false,
            'items': [
              {
                'sender_label': 'BANK',
                'received_at': '2026-12-31T05:00:00Z',
                'expires_at': '2026-12-31T05:05:00Z',
              },
            ],
          });
        }),
      );
      final r = await c.pending('sess');
      expect(seen.url.toString(), 'https://example.test/port/api/otp/pending');
      expect(seen.headers['Authorization'], 'Bearer sess');
      expect(r.ok, isTrue);
      expect(r.count, 1);
      expect(r.items.single.senderLabel, 'BANK');
    });

    test('pending without a session does not call the network', () async {
      var calls = 0;
      final c = PortOtpClient(
        httpClient: MockClient((req) async {
          calls++;
          return _json({'ok': true});
        }),
      );
      final r = await c.pending('');
      expect(r.unauthorized, isTrue);
      expect(calls, 0);
    });

    test('latest sends the grant in X-Unlock-Grant and keeps oldest-first order', () async {
      late http.Request seen;
      final c = PortOtpClient(
        httpClient: MockClient((req) async {
          seen = req;
          return _json({
            'ok': true,
            'count': 2,
            'items': [
              {'code': '111111', 'sender_label': 'A', 'received_at': '2026-12-31T05:00:00Z'},
              {'code': '222222', 'sender_label': 'B', 'received_at': '2026-12-31T05:01:00Z'},
            ],
          });
        }),
      );
      final r = await c.latest('sess', 'grant-1');
      expect(seen.headers['X-Unlock-Grant'], 'grant-1');
      expect(seen.headers['Authorization'], 'Bearer sess');
      expect(seen.url.query, isEmpty, reason: 'grant must not go in the URL');
      expect(r.items.map((e) => e.code).toList(), ['111111', '222222']);
      expect(r.first!.senderLabel, 'A');
    });

    test('latest reports 423 locked and 403 missing grant', () async {
      final locked = PortOtpClient(
        httpClient: MockClient((req) async => _json({'ok': false, 'error': 'gate_locked'}, 423)),
      );
      expect((await locked.latest('s', 'g')).locked, isTrue);
      final noGrant = PortOtpClient(
        httpClient: MockClient((req) async => _json({'ok': true})),
      );
      final r = await noGrant.latest('s', '');
      expect(r.ok, isFalse);
      expect(r.error, 'unlock_grant_required');
    });
  });

  group('PortOtpInboxCard', () {
    late List<String> clipboard;

    setUp(() {
      clipboard = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard.add((call.arguments as Map)['text'] as String);
            }
            return null;
          });
    });

    Future<PortSessionStore> signedIn() async {
      final s = PortSessionStore(
        storage: MemoryPortSessionStorage(),
        client: PortBackendClient(sessionToken: 'sess'),
      );
      await s.load();
      return s;
    }

    testWidgets('shows the card when a code is pending and reads it after the passphrase', (tester) async {
      var pendingCount = 1;
      final grants = <String>[];
      final mock = MockClient((req) async {
        if (req.url.path.endsWith('/api/otp/pending')) {
          return _json({
            'ok': true,
            'count': pendingCount,
            'locked': false,
            'items': [
              for (var i = 0; i < pendingCount; i++)
                {'sender_label': 'OTPTEST-BANK', 'received_at': '2026-12-31T05:00:00Z'},
            ],
          });
        }
        if (req.url.path.endsWith('/api/otp/latest')) {
          grants.add(req.headers['X-Unlock-Grant'] ?? '');
          pendingCount = 0;
          return _json({
            'ok': true,
            'count': 1,
            'items': [
              {'code': '730194', 'sender_label': 'OTPTEST-BANK'},
            ],
          });
        }
        return _json({}, 404);
      });
      final session = await signedIn();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PortOtpInboxCard(
              client: PortOtpClient(httpClient: mock),
              session: session,
              requestGrant: () async => (grant: 'grant-ok', message: ''),
              pollInterval: const Duration(seconds: 5),
              showFor: const Duration(seconds: 60),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('收到验证码 · 来自 OTPTEST-BANK'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('port-otp-inbox-tile')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(grants, ['grant-ok']);
      expect(find.textContaining('730194'), findsOneWidget);
      expect(clipboard, ['730194']);

      // Auto-clear after showFor.
      await tester.pump(const Duration(seconds: 61));
      expect(find.textContaining('730194'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('failed passphrase does not read codes', (tester) async {
      var latestCalls = 0;
      final mock = MockClient((req) async {
        if (req.url.path.endsWith('/api/otp/pending')) {
          return _json({
            'ok': true,
            'count': 1,
            'locked': false,
            'items': [
              {'sender_label': 'SMS', 'received_at': '2026-12-31T05:00:00Z'},
            ],
          });
        }
        latestCalls++;
        return _json({'ok': true, 'items': []});
      });
      final session = await signedIn();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PortOtpInboxCard(
              client: PortOtpClient(httpClient: mock),
              session: session,
              requestGrant: () async => (grant: '', message: '口令不对，未读取验证码'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('port-otp-inbox-tile')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(latestCalls, 0);
      expect(find.text('口令不对，未读取验证码'), findsOneWidget);
      expect(clipboard, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('hidden when nothing is pending or not signed in', (tester) async {
      final mock = MockClient((req) async => _json({'ok': true, 'count': 0, 'items': []}));
      final session = await signedIn();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PortOtpInboxCard(client: PortOtpClient(httpClient: mock), session: session),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('port-otp-inbox-card')), findsNothing);

      final signedOut = PortSessionStore(storage: MemoryPortSessionStorage());
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PortOtpInboxCard(
              client: PortOtpClient(
                httpClient: MockClient((req) async {
                  calls++;
                  return _json({'ok': true, 'count': 1, 'items': []});
                }),
              ),
              session: signedOut,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, 0);
      expect(find.byKey(const ValueKey('port-otp-inbox-card')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
