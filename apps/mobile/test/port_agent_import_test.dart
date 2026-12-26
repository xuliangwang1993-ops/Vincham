import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/pages/gate_page.dart';
import 'package:soundtitle/pages/vincham_shell.dart';

void main() {
  testWidgets('Port imports a browser/agent roster', (tester) async {
    final dir = Directory.systemTemp.createTempSync('st-port-import-');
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
    await tester.ensureVisible(find.text('批量导入名单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量导入名单'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      'Safari,浏览器\nChrome,浏览器\nCline,Agent\nContinue',
    );
    await tester.tap(find.text('已由我授权这些浏览器 / Agent 接入 Port'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '导入'));
    await tester.pumpAndSettle();

    expect(find.text('Safari'), findsOneWidget);
    expect(find.text('Chrome'), findsOneWidget);
    expect(find.text('Cline'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
  });
}
