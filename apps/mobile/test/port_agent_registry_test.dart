import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/gate_page.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/platform/port_agent_registry.dart';

void main() {
  test(
    'PortAgentRegistryStore round-trips and ignores malformed records',
    () async {
      final dir = Directory.systemTemp.createTempSync('st-port-agent-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/soundtitle/registered-port-agents.json';

      const record = RegisteredPortAgent(
        id: 'port_agent_1',
        label: 'Cline',
        kind: PortAgentKind.agent,
        registeredAtMs: 1000,
      );
      await PortAgentRegistryStore.save(path, const [record]);

      final loaded = await PortAgentRegistryStore.load(path);
      expect(loaded, const [record]);

      File(path).writeAsStringSync(
        '[{"id":"ok","label":"Safari","kind":"browser","registered_at_ms":2},'
        '{"id":"","label":"bad","kind":"browser","registered_at_ms":2}]',
      );
      final parsed = await PortAgentRegistryStore.load(path);
      expect(parsed.length, 1);
      expect(parsed.first.label, 'Safari');
    },
  );

  testWidgets('Port registers and revokes a browser or agent', (tester) async {
    final dir = Directory.systemTemp.createTempSync('st-port-agent-widget-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/soundtitle/registered-port-agents.json';

    await tester.pumpWidget(
      MaterialApp(
        home: VinChamShell(
          keyState: KeyState.redDayOne,
          gateReadiness: null,
          agents: const <GateAgentInfo>[],
          auditValid: true,
          portAgentRegistryPath: path,
          portAgentRegistrySaver: (path, records) async {},
        ),
      ),
    );
    await tester.tap(find.text('Port'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('已注册浏览器 / Agent'),
      200,
      scrollable: find.byType(Scrollable),
    );

    expect(find.text('尚无注册的浏览器或 Agent。'), findsOneWidget);

    await tester.ensureVisible(find.text('注册浏览器 / Agent'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('注册浏览器 / Agent'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Cline');
    await tester.tap(find.text('已由我授权接入 Port'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '注册'));
    await tester.pumpAndSettle();

    expect(find.text('Cline'), findsOneWidget);

    await tester.tap(find.text('注销'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '注销'));
    await tester.pumpAndSettle();

    expect(find.text('Cline'), findsNothing);
    expect(find.text('尚无注册的浏览器或 Agent。'), findsOneWidget);
  });
}
