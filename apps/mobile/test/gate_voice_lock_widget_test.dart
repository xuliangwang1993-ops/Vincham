import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/gate_lock/gate_voice_lock_host.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/gate_lock/voice_lock_store.dart';

import 'lock_fakes.dart';

class ScriptedSpeech implements VoiceLockSpeech {
  ScriptedSpeech(this.lines);
  final List<String?> lines;
  int calls = 0;

  @override
  String get description => 'scripted';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    final t = lines[calls < lines.length ? calls : lines.length - 1];
    calls++;
    return SpokenAttempt(transcript: t);
  }
}

void main() {
  testWidgets('lock view blocks gate actions and unlocks on correct phrase', (
    tester,
  ) async {
    var gateActions = 0;
    final controller = GateVoiceLockController(
      session: mockLockSession(),
      hubSync: TestHub(),
      store: MemoryVoiceLockStore(),
      speech: ScriptedSpeech(['我不知道口令', '今天天气真不错']),
      voiceprint: const MatchedVoiceprint(),
    );
    await controller.load();
    addTearDown(controller.dispose);
    await controller.setPassphrase('今天天气真不错');
    expect(controller.isLocked, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            GateVoiceLockHost(controller: controller, child: child!),
        home: Scaffold(
          body: Column(
            children: [
              FilledButton(
                key: const ValueKey('port-voice-switch'),
                onPressed: () => gateActions++,
                child: const Text('语音切换'),
              ),
              FilledButton(
                key: const ValueKey('port-mic-reclaim'),
                onPressed: () => gateActions++,
                child: const Text('收回麦克风'),
              ),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            onDestinationSelected: (_) => gateActions++,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.hub), label: 'Gate'),
              NavigationDestination(icon: Icon(Icons.tune), label: 'Setting'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('gate-voice-lock-view')), findsOneWidget);

    // Taps on gate actions and other tabs land on the lock view, not the app.
    await tester.tap(
      find.byKey(const ValueKey('port-voice-switch')),
      warnIfMissed: false,
    );
    await tester.tap(
      find.byKey(const ValueKey('port-mic-reclaim')),
      warnIfMissed: false,
    );
    await tester.tap(find.text('Setting'), warnIfMissed: false);
    await tester.pump();
    expect(gateActions, 0);

    // Android back does not dismiss the lock.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-voice-lock-view')), findsOneWidget);
    expect(controller.isLocked, isTrue);

    // Wrong phrase keeps it locked.
    await tester.tap(find.byKey(const ValueKey('gate-voice-lock-unlock')));
    await tester.pumpAndSettle();
    expect(controller.isLocked, isTrue);
    expect(find.textContaining('口令不对'), findsOneWidget);

    // Correct phrase unlocks after server approval.
    await tester.tap(find.byKey(const ValueKey('gate-voice-lock-unlock')));
    await tester.pumpAndSettle();
    expect(controller.isLocked, isFalse);
    expect(find.byKey(const ValueKey('gate-voice-lock-view')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('port-voice-switch')));
    await tester.pump();
    expect(gateActions, 1);

    // Let the idle re-lock timer (started by the tap above) fire, so no timer
    // is pending when the tree is disposed (checked before tearDown on
    // Flutter 3.47).
    await tester.pump(const Duration(seconds: 121));
  });

  testWidgets('app pause and resume re-lock gate', (tester) async {
    final controller = GateVoiceLockController(
      session: mockLockSession(),
      hubSync: TestHub(),
      store: MemoryVoiceLockStore(),
      speech: ScriptedSpeech(['今天天气真不错']),
      voiceprint: const MatchedVoiceprint(),
    );
    await controller.load();
    addTearDown(controller.dispose);
    await controller.setPassphrase('今天天气真不错');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            GateVoiceLockHost(controller: controller, child: child!),
        home: const Scaffold(body: Text('gate')),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('gate-voice-lock-unlock')));
    await tester.pumpAndSettle();
    expect(controller.isLocked, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(controller.isLocked, isTrue);
    expect(find.byKey(const ValueKey('gate-voice-lock-view')), findsOneWidget);
  });

  testWidgets('idle timeout re-locks gate', (tester) async {
    final controller = GateVoiceLockController(
      session: mockLockSession(),
      hubSync: TestHub(),
      store: MemoryVoiceLockStore(),
      speech: ScriptedSpeech(['今天天气真不错']),
      voiceprint: const MatchedVoiceprint(),
    );
    await controller.load();
    addTearDown(controller.dispose);
    await controller.setPassphrase('今天天气真不错');
    await controller.updateOptions(idleTimeoutSeconds: 30);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            GateVoiceLockHost(controller: controller, child: child!),
        home: const Scaffold(body: Text('gate')),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('gate-voice-lock-unlock')));
    await tester.pumpAndSettle();
    expect(controller.isLocked, isFalse);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(controller.isLocked, isTrue);
  });

  testWidgets('no lock view when the lock is not enabled', (tester) async {
    final controller = GateVoiceLockController(
      session: mockLockSession(),
      hubSync: TestHub(),
      store: MemoryVoiceLockStore(),
      speech: ScriptedSpeech([null]),
    );
    await controller.load();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            GateVoiceLockHost(controller: controller, child: child!),
        home: const Scaffold(body: Text('gate')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-voice-lock-view')), findsNothing);
    expect(find.text('gate'), findsOneWidget);
  });
}
