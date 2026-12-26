import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/key_state.dart';
import 'package:soundtitle/components/vincham_four_state_lamp.dart';
import 'package:soundtitle/pages/vincham_shell.dart';

void main() {
  testWidgets('lamp defaults to dark_red label when state is null', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: VinChamFourStateLamp())),
    );
    expect(find.text('暗红：未通过，未接通'), findsOneWidget);
    expect(find.text('未登录或后端未接通'), findsOneWidget);
  });

  testWidgets('VinChamShell _ControlTab uses injected voiceStatusLoader', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VinChamShell(
          keyState: KeyState.redDayOne,
          gateReadiness: null,
          agents: const [],
          auditValid: true,
          voiceStatusLoader: () async => {
            'lamp': 'bright_green',
            'lamp_label_pm': '亮绿：已通过，已接通',
            'passed': true,
            'connected': true,
            'identity_registered': true,
            'sample_count': 7,
            'voiced_seconds': 15.0,
            'consistency': 0.91,
            'thresholds': {'min_samples': 5},
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('亮绿：已通过，已接通'), findsOneWidget);
    expect(find.text('7 / 5（15.0s）'), findsOneWidget);
    expect(find.text('0.91'), findsOneWidget);
    expect(find.text('系统锁屏'), findsOneWidget);
    expect(find.text('4 / 5'), findsNothing);
  });
}
