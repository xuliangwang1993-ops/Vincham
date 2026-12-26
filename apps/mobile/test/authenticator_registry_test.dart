import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/gate_page.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/platform/authenticator_registry.dart';

void main() {
  test(
    'AuthenticatorRegistryStore round-trips and ignores malformed records',
    () async {
      final dir = Directory.systemTemp.createTempSync('st-auth-reg-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/soundtitle/authenticator-registry.json';

      const record = AuthorizedAuthenticator(
        id: 'auth_1',
        label: '本机 Authenticator',
        kind: AuthenticatorKind.totp,
        authorizedAtMs: 1000,
      );
      await AuthenticatorRegistryStore.save(path, const [record]);

      final loaded = await AuthenticatorRegistryStore.load(path);
      expect(loaded, const [record]);

      final file = File(path);
      file.writeAsStringSync(
        '[{"id":"ok","label":"短信","kind":"sms","authorized_at_ms":2},'
        '{"id":"","label":"bad","kind":"sms","authorized_at_ms":2},'
        '{"id":"bad2","label":"x","kind":"unknown","authorized_at_ms":2}]',
      );
      final parsed = await AuthenticatorRegistryStore.load(path);
      expect(parsed.length, 1);
      expect(parsed.first.label, '短信');
    },
  );

  testWidgets('Port registers and revokes an authorized authenticator', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('st-auth-widget-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/soundtitle/authenticator-registry.json';

    await tester.pumpWidget(
      MaterialApp(
        home: VinChamShell(
          keyState: KeyState.redDayOne,
          gateReadiness: null,
          agents: const <GateAgentInfo>[],
          auditValid: true,
          authenticatorRegistryPath: path,
          authenticatorRegistrySaver: (path, records) async {},
        ),
      ),
    );
    await tester.tap(find.text('Port'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('已授权验证器'),
      200,
      scrollable: find.byType(Scrollable),
    );

    expect(find.text('已授权验证器'), findsOneWidget);
    expect(find.text('尚无授权登记的验证器。'), findsOneWidget);

    await tester.tap(find.text('登记验证器'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '测试验证器');
    await tester.tap(find.text('已在验证器上完成授权'));
    await tester.pump();
    await tester.tap(find.text('登记授权'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(find.text('测试验证器'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '撤销'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(find.text('测试验证器'), findsNothing);
    expect(find.text('尚无授权登记的验证器。'), findsOneWidget);
  });
}
