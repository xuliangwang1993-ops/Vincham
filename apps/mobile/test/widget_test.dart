import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/app.dart';
import 'package:soundtitle/design/soundtitle_theme.dart';
import 'package:soundtitle/design/vincham_theme.dart';
import 'package:soundtitle/pages/audit_page.dart';
import 'package:soundtitle/gate/gate_agent_info.dart';
import 'package:soundtitle/pages/gate_readiness_page.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/platform/settings_store.dart';
import 'package:soundtitle/bridge/generated/audit.dart';
import 'package:soundtitle/bridge/generated/error.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/bridge/generated/totp_vault.dart';
import 'package:soundtitle/bridge/generated/error.dart' as rust;
import 'package:soundtitle/pages/totp_policy_page.dart';
import 'package:soundtitle/pages/totp_page.dart' as totp_page;

void main() {


  test('TOTP page widget builds', () {
    expect(
      const totp_page.TotpPage(key: ValueKey("totp")),
      isA<totp_page.TotpPage>(),
    );
  });

  testWidgets(
    'Vin-Cham shell opens on the Control tab in red-key locked state',
    (tester) async {
      await tester.pumpWidget(const SoundTitleApp());
      expect(find.text('VIN·CHAM'), findsOneWidget);
      expect(find.text('身份中枢'), findsOneWidget);
      expect(find.text('红钥匙 · 未验证'), findsOneWidget);
      expect(find.text('Gate'), findsOneWidget);
      expect(find.text('Port'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('暂停钥匙'),
        200,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('暂停钥匙'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('吊销钥匙'),
        200,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('吊销钥匙'), findsOneWidget);
    },
  );

  test('Vin-Cham skins follow the two wireframe palettes', () {
    final porcelain = buildVinChamTheme(VinChamSkin.porcelainRedwood);
    expect(porcelain.scaffoldBackgroundColor, const Color(0xFFF7F5EF));
    expect(porcelain.colorScheme.primary, const Color(0xFF214B76));
    expect(porcelain.colorScheme.secondary, const Color(0xFF9B2D2F));
    expect(porcelain.colorScheme.error, const Color(0xFF9B2D2F));
    expect(porcelain.brightness, Brightness.light);

    final brass = buildVinChamTheme(VinChamSkin.brassMechanical);
    expect(brass.scaffoldBackgroundColor, const Color(0xFF17191B));
    expect(brass.colorScheme.primary, const Color(0xFF9E7C43));
    expect(brass.colorScheme.secondary, const Color(0xFFC64A3F));
    expect(brass.brightness, Brightness.dark);
  });

  testWidgets('Vin-Cham shell renders both skins and keeps tab state', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildSoundTitleTheme(),
        home: const VinChamShell(
          keyState: KeyState.redDayOne,
          gateReadiness: null,
          agents: <GateAgentInfo>[],
          auditValid: true,
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('vincham-shell-soundtitleNight')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('red-key-lantern')), findsOneWidget);
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor,
      const Color(0xFF0A0B1A),
    );
    expect(find.byType(LinearProgressIndicator), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('vincham-skin-toggle')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('vincham-shell-brassMechanical')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('vincham-skin-toggle')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('vincham-shell-soundtitleNight')),
      findsOneWidget,
    );

    await tester.tap(find.text('Gate'));
    await tester.pumpAndSettle();
    // The spoken lock lives in Settings now; Gate keeps the mic and MCP.
    expect(find.byKey(const ValueKey('gate-voice-lock-settings')), findsNothing);
    expect(find.byKey(const ValueKey('port-mic-strip')), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );

    for (final tab in ['Port', 'Settings', 'Control']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Vin-Cham green key uses jade styling at narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildSoundTitleTheme(),
        home: const VinChamShell(
          keyState: KeyState.greenActive,
          gateReadiness: null,
          agents: <GateAgentInfo>[],
          auditValid: true,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('green-key-jade')), findsOneWidget);
    expect(find.text('绿钥匙 · 已上弦'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('只调参数，不触碰本人确认令牌。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });


  testWidgets('Core not ready keeps the Control tab locked', (tester) async {
    await tester.pumpWidget(const SoundTitleApp());
    expect(find.text('审计链校验未通过：授权保持关闭。'), findsOneWidget);
    await tester.tap(find.text('Gate'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );
  });

  testWidgets(
    'settings and history paths render without horizontal overflow at narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildSoundTitleTheme(),
          home: const VinChamShell(
            keyState: KeyState.redDayOne,
            ssoAuthenticated: true,
            gateReadiness: null,
            agents: <GateAgentInfo>[],
            auditValid: true,
          ),
        ),
      );
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('只调参数，不触碰本人确认令牌。'), findsOneWidget);
      expect(find.text('声纹阈值'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );






  testWidgets(
    'Gate readiness page shows unconnected state without authorizing',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: GateReadinessPage()));
      expect(find.text('只读 readiness'), findsOneWidget);
      expect(find.text('生产授权入口关闭'), findsOneWidget);
      expect(find.textContaining('readiness 为 false'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Gate readiness renders read-only values', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GateReadinessPage(
          readiness: GateReadiness(
            transportReady: false,
            captureReady: false,
            activeChallenges: 0,
            activeTokens: 0,
            lowRiskDenoiseAllowed: true,
            greenOperationsAllowed: false,
          ),
        ),
      ),
    );
    expect(find.text('false'), findsWidgets);
    expect(find.text('0'), findsNWidgets(2));
    expect(find.text('true'), findsOneWidget);
    expect(find.text('生产授权入口关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });




  testWidgets(
    'audit page shows loading then Rust error message without claiming consistency',
    (tester) async {
      final completer = Completer<List<AuditEvent>>();
      await tester.pumpWidget(
        MaterialApp(
          home: AuditPage(
            loadEvents: ({int limit = 50, String? cursor}) => completer.future,
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('加载中…'), findsOneWidget);
      completer.completeError(
        const SoundTitleError(
          code: SoundTitleErrorCode.auditChainInvalid,
          message: 'audit chain verification failed',
          retryable: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('审计明细加载失败'), findsOneWidget);
      expect(find.text('audit chain verification failed'), findsOneWidget);
      expect(find.textContaining('一致'), findsNothing);
      expect(find.textContaining('evt_'), findsNothing);
      expect(find.text('外部回滚锚点未接入'), findsOneWidget);
      expect(find.textContaining('只读，不写事件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('audit page renders real events and loads more by last eventId', (
    tester,
  ) async {
    final limits = <int>[];
    final cursors = <String?>[];
    final first = _auditEvent(
      eventId: 'evt_00000000000000000000000000000001',
      eventType: 'enrollment.password',
      actor: 'owner-device-0001',
      outcome: 'denied',
      timestampMs: 1767225600000,
      payloadSha256: 'payload-secret-abc123',
      eventHash: 'abcdef0123456789'.padRight(64, '0'),
    );
    final second = _auditEvent(
      eventId: 'evt_00000000000000000000000000000002',
      eventType: 'gate.verify',
      actor: 'agent-01',
      outcome: 'allowed',
      timestampMs: 1767225660000,
      payloadSha256: 'another-payload-secret',
      eventHash: '1234567890abcdef'.padRight(64, 'f'),
    );
    final older = _auditEvent(
      eventId: 'evt_00000000000000000000000000000003',
      eventType: 'core.initialize',
      actor: 'owner-device-0001',
      outcome: 'ok',
      timestampMs: 1767225540000,
      payloadSha256: 'older-payload-secret',
      eventHash: 'fedcba9876543210'.padRight(64, 'a'),
    );
    Future<List<AuditEvent>> loader({int limit = 50, String? cursor}) async {
      limits.add(limit);
      cursors.add(cursor);
      if (cursor == null) return [first, second];
      if (cursor == second.eventId) return [older];
      return const <AuditEvent>[];
    }

    await tester.pumpWidget(MaterialApp(home: AuditPage(loadEvents: loader)));
    await tester.pumpAndSettle();
    expect(limits, [50]);
    expect(cursors, [null]);
    expect(find.text('enrollment.password'), findsOneWidget);
    expect(find.text('denied'), findsOneWidget);
    expect(find.text('owner-device-0001'), findsOneWidget);
    expect(find.text(_formatLocalTime(1767225600000)), findsOneWidget);
    expect(find.text('abcdef012345'), findsOneWidget);
    expect(find.textContaining('payload-secret'), findsNothing);
    expect(find.text('abcdef0123456789'.padRight(64, '0')), findsNothing);

    await tester.scrollUntilVisible(
      find.text('加载更多'),
      250,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('加载更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(cursors, [null, second.eventId]);
    expect(limits, [50, 50]);
    await tester.scrollUntilVisible(
      find.text('core.initialize'),
      250,
      scrollable: find.byType(Scrollable),
    );
    expect(find.text('core.initialize'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('加载更多'),
      250,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('加载更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(cursors, [null, second.eventId, older.eventId]);
    await tester.scrollUntilVisible(
      find.text('已到最早事件'),
      250,
      scrollable: find.byType(Scrollable),
    );
    expect(find.text('已到最早事件'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit page shows empty hint and invents no events', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async =>
              const <AuditEvent>[],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无审计事件'), findsOneWidget);
    expect(find.textContaining('evt_'), findsNothing);
    expect(find.text('加载更多'), findsNothing);
    expect(find.text('外部回滚锚点未接入'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit page renders real rows without overflow at narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final event = _auditEvent(
      eventId: 'evt_00000000000000000000000000000004',
      eventType: 'gate.challenge.replay.detected',
      actor: 'owner-device-0001-with-a-long-installation-identifier',
      outcome: 'denied',
      timestampMs: 1767225900000,
      payloadSha256: 'narrow-payload-secret',
      eventHash: '0011223344556677'.padRight(64, 'b'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async => [event],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(event.eventType), findsOneWidget);
    expect(find.text(event.actor), findsOneWidget);
    expect(find.text('001122334455'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('加载更多'),
      200,
      scrollable: find.byType(Scrollable),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'audit page export button is enabled by default once binding is wired',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: AuditPage(
            loadEvents: ({int limit = 50, String? cursor}) async =>
                const <AuditEvent>[],
            exportJsonl: () async => '{}\n',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('导出 JSONL'), findsOneWidget);
      final button = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('audit-export-jsonl')),
      );
      expect(button.onPressed, isNotNull);
      expect(find.textContaining('待绑定'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('audit page exports JSONL to clipboard through wired exporter', (
    tester,
  ) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>;
            copied.add(args['text'] as String);
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const jsonl = '{"event_type":"core.initialize"}\n';
    var exports = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async =>
              const <AuditEvent>[],
          exportJsonl: () async {
            exports += 1;
            return jsonl;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('待绑定'), findsNothing);
    await tester.ensureVisible(find.text('导出 JSONL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出 JSONL'));
    await tester.pumpAndSettle();
    expect(exports, 1);
    expect(copied, [jsonl]);
    expect(find.text('已复制 JSONL 到剪贴板'), findsOneWidget);
    expect(find.text('导出 JSONL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit page shows Rust export error without copying', (
    tester,
  ) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>;
            copied.add(args['text'] as String);
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: AuditPage(
          loadEvents: ({int limit = 50, String? cursor}) async =>
              const <AuditEvent>[],
          exportJsonl: () async {
            throw const SoundTitleError(
              code: SoundTitleErrorCode.auditChainInvalid,
              message: 'audit chain verification failed',
              retryable: false,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('导出 JSONL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出 JSONL'));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    expect(find.text('audit chain verification failed'), findsOneWidget);
    expect(find.textContaining('已复制'), findsNothing);
    expect(tester.takeException(), isNull);
  });





  test('TOTP policy page can be constructed with the default loader', () {
    expect(
      const TotpPolicyPage(key: ValueKey('totp-policy')),
      isA<TotpPolicyPage>(),
    );
  });

  testWidgets('TOTP policy page shows 未接入 and the Rust message on error', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TotpPolicyPage(
          loadStatus: () => Future<TotpPolicyStatus>.error(
            const rust.SoundTitleError(
              code: rust.SoundTitleErrorCode.internal,
              message: 'SoundTitle core is not initialized',
              retryable: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('TOTP 策略'), findsOneWidget);
    expect(find.text('策略快照'), findsOneWidget);
    expect(find.text('未接入'), findsNWidgets(6));
    expect(find.text('SoundTitle core is not initialized'), findsOneWidget);
    expect(find.textContaining('只读状态，不授权'), findsOneWidget);
    expect(find.text('true'), findsNothing);
    expect(find.text('false'), findsNothing);
    for (final field in const [
      'vault_open',
      'account_count',
      'red_key_requires_biometric',
      'green_key_requires_voiceprint',
      'production_authorization_enabled',
    ]) {
      expect(find.text(field), findsOneWidget);
    }
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TOTP policy page shows 加载中 until the status resolves', (
    tester,
  ) async {
    final pending = Completer<TotpPolicyStatus>();
    await tester.pumpWidget(
      MaterialApp(home: TotpPolicyPage(loadStatus: () => pending.future)),
    );
    await tester.pump();
    expect(find.text('加载中'), findsNWidgets(6));
    expect(find.text('未接入'), findsNothing);
    expect(find.text('false'), findsNothing);
    pending.complete(
      const TotpPolicyStatus(
        vaultOpen: false,
        accountCount: 0,
        redKeyRequiresBiometric: true,
        greenKeyRequiresVoiceprint: true,
        productionAuthorizationEnabled: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('加载中'), findsNothing);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('false'), findsNWidgets(2));
    expect(find.text('true'), findsNWidgets(2));
    expect(find.text('0'), findsOneWidget);
  });

  testWidgets(
    'TOTP policy page shows real status values read-only at narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: TotpPolicyPage(
            loadStatus: () async => const TotpPolicyStatus(
              vaultOpen: true,
              accountCount: 2,
              redKeyRequiresBiometric: true,
              greenKeyRequiresVoiceprint: true,
              productionAuthorizationEnabled: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('只读状态，不授权'), findsOneWidget);
      expect(find.text('只读'), findsOneWidget);
      expect(find.text('未接入'), findsNothing);
      expect(find.text('加载中'), findsNothing);
      expect(find.text('true'), findsNWidgets(3));
      expect(find.text('false'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('生产授权已启用'), findsOneWidget);
      expect(find.text('production_authorization_enabled'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(Switch), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );



  testWidgets(
    'TotpReadPage shows refresh error on expiry without crashing or retrying',
    (tester) async {
      final account = _totpAccount();
      var loads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: totp_page.TotpReadPage(
            account: account,
            loadCode: (accountId) async {
              loads += 1;
              if (loads == 1) {
                return const TotpCode(
                  accountId: 'acct-totp-1',
                  code: '123456',
                  remainingMs: 1000,
                );
              }
              throw const rust.SoundTitleError(
                code: rust.SoundTitleErrorCode.storageFailure,
                message: 'TOTP vault is locked',
                retryable: false,
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('剩余 1 秒'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(loads, 2);
      expect(find.text('剩余 0 秒'), findsOneWidget);
      expect(find.text('TOTP vault is locked'), findsOneWidget);
      expect(find.text('123456'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(loads, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TotpReadPage complete status only says 读取完成 and never claims authorization',
    (tester) async {
      final account = _totpAccount();
      final heard = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: totp_page.TotpReadPage(
            account: account,
            loadCode: (accountId) async => const TotpCode(
              accountId: 'acct-totp-1',
              code: '123456',
              remainingMs: 30000,
            ),
            hearDigit: (accountId, digit) async {
              heard.add(digit);
              return const TotpReadResult(
                accountId: 'acct-totp-1',
                status: 'complete',
                matched: 6,
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('123456'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pump();
      await tester.pump();
      expect(heard, [1]);
      expect(find.text('读取完成'), findsOneWidget);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.textContaining('通过'), findsNothing);
      expect(find.textContaining('成功'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TotpReadPage keeps mismatch, unknown, expired reload and matched behavior',
    (tester) async {
      final account = _totpAccount();
      var loads = 0;
      final statuses = ['mismatch', 'unknown', 'expired', 'matched'];
      var call = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: totp_page.TotpReadPage(
            account: account,
            loadCode: (accountId) async {
              loads += 1;
              return TotpCode(
                accountId: 'acct-totp-1',
                code: loads == 1 ? '111111' : '222222',
                remainingMs: 30000,
              );
            },
            hearDigit: (accountId, digit) async {
              final status = statuses[call];
              call += 1;
              return TotpReadResult(
                accountId: 'acct-totp-1',
                status: status,
                matched: status == 'matched' ? 2 : 0,
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('111111'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pump();
      await tester.pump();
      expect(find.text('读错一位，已从头开始'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pump();
      await tester.pump();
      expect(find.text('验证状态未知'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(loads, 2);
      expect(find.text('222222'), findsOneWidget);
      expect(find.text('剩余 30 秒'), findsOneWidget);
      expect(find.text('用键盘逐位输入刚才读出的数字，核验不发送到网络。'), findsOneWidget);
      await tester.tap(find.text('2'));
      await tester.pump();
      await tester.pump();
      expect(find.text('·'), findsNWidgets(4));
      expect(find.text('2'), findsNWidgets(3));
      expect(find.text('用键盘逐位输入刚才读出的数字，核验不发送到网络。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'TotpReadPage ticks remaining seconds, refreshes on expiry and cancels timer on dispose',
    (tester) async {
      final account = _totpAccount();
      var loads = 0;
      const first = TotpCode(
        accountId: 'acct-totp-1',
        code: '123456',
        remainingMs: 3000,
      );
      const second = TotpCode(
        accountId: 'acct-totp-1',
        code: '654321',
        remainingMs: 2000,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: totp_page.TotpReadPage(
            account: account,
            loadCode: (accountId) async {
              expect(accountId, account.accountId);
              final code = loads == 0 ? first : second;
              loads += 1;
              return code;
            },
          ),
        ),
      );
      await tester.pump();
      expect(loads, 1);
      expect(find.text('123456'), findsOneWidget);
      expect(find.text('剩余 3 秒'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('剩余 2 秒'), findsOneWidget);
      expect(loads, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('剩余 1 秒'), findsOneWidget);
      expect(loads, 1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(loads, 2);
      expect(find.text('654321'), findsOneWidget);
      expect(find.text('剩余 2 秒'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(loads, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Gate readiness page shows Rust error and not-wired state without fake values',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: GateReadinessPage(
            loadReadiness: () async =>
                throw StateError('rust_core_uninitialized'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('未接入'), findsWidgets);
      expect(find.textContaining('rust_core_uninitialized'), findsOneWidget);
      expect(find.textContaining('只读 readiness，不授权'), findsOneWidget);
      expect(find.text('true'), findsNothing);
      expect(find.text('false'), findsNothing);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.textContaining('已通过'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(ElevatedButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Gate readiness page loads live fields, shows unready reason, and fits narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: GateReadinessPage(
            loadReadiness: () async => const GateReadiness(
              transportReady: false,
              captureReady: true,
              activeChallenges: 2,
              activeTokens: 1,
              lowRiskDenoiseAllowed: true,
              greenOperationsAllowed: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已读取'), findsOneWidget);
      expect(find.textContaining('只读 readiness，不授权'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('true'), findsNWidgets(2));
      expect(find.text('false'), findsNWidgets(2));
      expect(find.textContaining('不能申请 Challenge'), findsOneWidget);
      expect(find.textContaining('transport_ready=false'), findsOneWidget);
      expect(find.textContaining('已授权'), findsNothing);
      expect(find.textContaining('已通过'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(ElevatedButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Setting tab adjusts thresholds and persists them without touching a token',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('st-setting-widget-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settingsPath = '${dir.path}/soundtitle/voice-settings.json';
      await tester.runAsync(
        () => SettingsStore.save(
          settingsPath,
          const VoiceSettings(voiceThreshold: 0.80, livenessThreshold: 0.90),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VinChamShell(
            keyState: KeyState.redDayOne,
            gateReadiness: null,
            agents: const [],
            auditValid: true,
            settingsPath: settingsPath,
            initialSettings: const VoiceSettings(
              voiceThreshold: 0.80,
              livenessThreshold: 0.90,
            ),
            settingsSaver: (path, settings) async {
              // Synchronous write: fake async cannot complete real async IO.
              final f = File(path);
              f.parent.createSync(recursive: true);
              f.writeAsStringSync(
                '{"voiceThreshold":${settings.voiceThreshold},'
                '"livenessThreshold":${settings.livenessThreshold},'
                '"modelEndpoint":"${settings.modelEndpoint}",'
                '"hashParams":"${settings.hashParams}"}',
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();

      expect(find.text('只调参数，不触碰本人确认令牌。'), findsOneWidget);
      expect(find.textContaining('本人确认令牌'), findsOneWidget);
      expect(find.text('0.80'), findsOneWidget);
      expect(find.text('0.90'), findsOneWidget);
      expect(find.text('模型端点'), findsOneWidget);
      expect(find.text('本地优先'), findsOneWidget);
      expect(find.text('哈希参数'), findsOneWidget);
      expect(find.text('SHA-256 · v1'), findsOneWidget);
      expect(find.text('暂不支持修改'), findsNWidgets(2));
      expect(find.byType(Slider), findsNWidgets(2));
      expect(find.textContaining('授权'), findsNothing);

      final voiceSlider = find.byKey(const ValueKey('voice-threshold-slider'));
      tester.widget<Slider>(voiceSlider).onChanged!(0.72);
      await tester.pump();
      expect(find.text('0.72'), findsOneWidget);

      final livenessSlider = find.byKey(
        const ValueKey('liveness-threshold-slider'),
      );
      tester.widget<Slider>(livenessSlider).onChanged!(0.93);
      await tester.pump();
      expect(find.text('0.93'), findsOneWidget);

      // Settings now hosts the spoken-lock card, so the save button sits
      // below the fold; scroll it into view before tapping.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('save-settings-button')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('save-settings-button')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(find.text('已保存到本地'), findsOneWidget);

      final saved = (await tester.runAsync(
        () => SettingsStore.load(settingsPath),
      ))!;
      expect(saved.voiceThreshold, 0.72);
      expect(saved.livenessThreshold, 0.93);
      expect(saved.modelEndpoint, '本地优先');
      expect(saved.hashParams, 'SHA-256 · v1');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Setting tab ignores a corrupt file and fits narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dir = Directory.systemTemp.createTempSync('st-setting-corrupt-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final settingsPath = '${dir.path}/voice-settings.json';
    final file = File(settingsPath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{broken');

    await tester.pumpWidget(
      MaterialApp(
        home: VinChamShell(
          keyState: KeyState.redDayOne,
          gateReadiness: null,
          agents: const [],
          auditValid: true,
          settingsPath: settingsPath,
          initialSettings: VoiceSettings.defaults,
        ),
      ),
    );
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('0.86'), findsOneWidget);
    expect(find.text('0.90'), findsOneWidget);
    expect(find.text('本地优先'), findsOneWidget);
    expect(find.text('SHA-256 · v1'), findsOneWidget);
    expect(find.text('暂不支持修改'), findsNWidgets(2));
    expect(find.textContaining('只调参数，不触碰本人确认令牌'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}

AuditEvent _auditEvent({
  required String eventId,
  required String eventType,
  required String actor,
  required String outcome,
  required int timestampMs,
  required String payloadSha256,
  required String eventHash,
}) => AuditEvent(
  eventId: eventId,
  eventType: eventType,
  actor: actor,
  outcome: outcome,
  timestampMs: timestampMs,
  payloadSha256: payloadSha256,
  previousHash: '0' * 64,
  eventHash: eventHash,
);

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _formatLocalTime(int timestampMs) {
  final local = DateTime.fromMillisecondsSinceEpoch(timestampMs).toLocal();
  return '${local.year}-${_twoDigits(local.month)}-${_twoDigits(local.day)} '
      '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}:'
      '${_twoDigits(local.second)}';
}

TotpAccountSummary _totpAccount() => const TotpAccountSummary(
  accountId: 'acct-totp-1',
  issuer: 'Example',
  label: 'alice@example.com',
  algorithm: 'SHA1',
  digits: 6,
  periodMs: 30000,
);
