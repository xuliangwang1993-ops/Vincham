import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/gate_lock/gate_voice_lock_host.dart';
import 'package:soundtitle/gate_lock/port_lock_audio.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/gate_lock/voice_lock_store.dart';
import 'package:soundtitle/gate_lock/voice_lock_voiceprint.dart';
import 'package:soundtitle/port/port_backend_client.dart';
import 'package:soundtitle/port/port_lock_verify.dart';
import 'package:soundtitle/port/port_session_store.dart';

import 'lock_fakes.dart';

Uint8List wav(int seed) =>
    Uint8List.fromList([82, 73, 70, 70, seed, seed + 1, 0, 1]);

Map<String, Object?> lockJson({
  String transcript = '今天天气真不错',
  String vp = 'matched',
  bool vpOk = true,
  bool padFlagged = false,
  bool sttOk = true,
}) => {
  'ok': true,
  'stt_ok': sttOk,
  'transcript': transcript,
  'stt_error': '',
  'voiceprint_status': vp,
  'voiceprint_ok': vpOk,
  if (vpOk) 'unlock_grant': 'fixture',
  'voiceprint_code': vp,
  'voiceprint_reason': 'reason $vp',
  'voiceprint_score': 88.0,
  'pad_result': padFlagged ? 'flagged' : 'passed',
  'pad_flagged': padFlagged,
  'audit_seq': 7,
};

class CountingBackend {
  CountingBackend(this.respond);
  final http.Response Function(http.Request req) respond;
  int calls = 0;
  final List<String?> auth = [];
  final List<String> paths = [];

  late final MockClient client = MockClient((req) async {
    calls++;
    auth.add(req.headers['Authorization'] ?? req.headers['authorization']);
    paths.add(req.url.path);
    return respond(req);
  });
}

http.Response jsonResponse(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

PortSessionStore signedInStore([String token = 'sess-1']) {
  final s = PortSessionStore(
    storage: MemoryPortSessionStorage(token),
    client: PortBackendClient(sessionToken: token),
  );
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PortLockVerifyResult parsing', () {
    test('matched requires voiceprint_ok', () {
      final r = PortLockVerifyResult.fromJson(
        200,
        Map<String, dynamic>.from(lockJson(vpOk: false)),
      );
      expect(r.voiceprintStatus, 'unavailable');
    });

    test('pad flagged is a mismatch even if status says matched', () {
      final r = PortLockVerifyResult.fromJson(
        200,
        Map<String, dynamic>.from(lockJson(padFlagged: true)),
      );
      expect(r.voiceprintStatus, 'mismatched');
    });

    test('unknown status is unavailable', () {
      final r = PortLockVerifyResult.fromJson(200, {
        'voiceprint_status': 'weird',
      });
      expect(r.voiceprintStatus, 'unavailable');
    });
  });

  group('Port session store', () {
    test('loads a stored token and clears it on sign out', () async {
      final storage = MemoryPortSessionStorage('abc');
      final s = PortSessionStore(storage: storage, client: PortBackendClient());
      expect(s.isSignedIn, isFalse);
      await s.load();
      expect(s.isSignedIn, isTrue);
      expect(s.token, 'abc');
      await s.signOut();
      expect(s.isSignedIn, isFalse);
      expect(storage.value, isNull);
    });

    test('remember stores the token', () async {
      final storage = MemoryPortSessionStorage();
      final s = PortSessionStore(storage: storage, client: PortBackendClient());
      await s.remember(' tok ');
      expect(s.token, 'tok');
      expect(storage.value, 'tok');
    });
  });

  group('voiceprint through /api/lock/verify', () {
    test('no session reports unavailable, never matched', () async {
      final v = PortLockAudioVerifier(
        session: PortSessionStore(
          storage: MemoryPortSessionStorage(),
          client: PortBackendClient(),
        ),
        httpClient: MockClient((_) async => jsonResponse(lockJson())),
      );
      final check = await PortBackendVoiceprint(verifier: v).check(wav(1));
      expect(check.outcome, VoiceprintOutcome.unavailable);
      expect(check.reason, contains('未登录'));
    });

    test('matched / mismatched / unavailable map correctly', () async {
      for (final (status, expected) in [
        ('matched', VoiceprintOutcome.matched),
        ('mismatched', VoiceprintOutcome.mismatched),
        ('unavailable', VoiceprintOutcome.unavailable),
      ]) {
        final backend = CountingBackend(
          (_) => jsonResponse(lockJson(vp: status, vpOk: status == 'matched')),
        );
        final v = PortLockAudioVerifier(
          session: signedInStore(),
          httpClient: backend.client,
        );
        final check = await PortBackendVoiceprint(verifier: v).check(wav(2));
        expect(check.outcome, expected, reason: status);
        expect(backend.paths.single, '/port/api/lock/verify');
        expect(backend.auth.single, 'Bearer sess-1');
      }
    });

    test('backend down reports unavailable', () async {
      final v = PortLockAudioVerifier(
        session: signedInStore(),
        httpClient: MockClient((_) async => throw Exception('offline')),
      );
      final check = await PortBackendVoiceprint(verifier: v).check(wav(3));
      expect(check.outcome, VoiceprintOutcome.unavailable);
    });

    test('expired session (401) is cleared and reported unavailable', () async {
      final store = signedInStore();
      final v = PortLockAudioVerifier(
        session: store,
        httpClient: MockClient((_) async => jsonResponse({}, 401)),
      );
      final check = await PortBackendVoiceprint(verifier: v).check(wav(4));
      expect(check.outcome, VoiceprintOutcome.unavailable);
      expect(store.isSignedIn, isFalse);
    });

    test('no audio reports unavailable', () async {
      final check = await const PortBackendVoiceprint().check(null);
      expect(check.outcome, VoiceprintOutcome.unavailable);
    });
  });

  group('Windows speech path', () {
    const media = MethodChannel('vincham.port/media');
    final calls = <String>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(media, (call) async {
            calls.add(call.method);
            if (call.method == 'startRecording') {
              return {'ok': true, 'message': 'rec'};
            }
            if (call.method == 'stopRecording') {
              return {'ok': true, 'bytes': wav(9), 'message': 'done'};
            }
            return null;
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(media, null);
    });

    test('records natively and transcribes via the backend', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final backend = CountingBackend((_) => jsonResponse(lockJson()));
      final v = PortLockAudioVerifier(
        session: signedInStore(),
        httpClient: backend.client,
      );
      final speech = PlatformVoiceLockSpeech(
        lockVerifier: v,
        windowsRecordDuration: Duration.zero,
      );
      final a = await speech.capture();
      expect(calls, ['startRecording', 'stopRecording']);
      expect(a.sttAvailable, isTrue);
      expect(a.transcript, '今天天气真不错');
      expect(a.wavBytes, wav(9));

      // The voiceprint step reuses the same upload.
      final vp = await PortBackendVoiceprint(verifier: v).check(a.wavBytes);
      expect(vp.outcome, VoiceprintOutcome.matched);
      expect(backend.calls, 1);
    });

    test('without a Port session Windows reports STT unavailable', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final backend = CountingBackend((_) => jsonResponse(lockJson()));
      final v = PortLockAudioVerifier(
        session: PortSessionStore(
          storage: MemoryPortSessionStorage(),
          client: PortBackendClient(),
        ),
        httpClient: backend.client,
      );
      final a = await PlatformVoiceLockSpeech(
        lockVerifier: v,
        windowsRecordDuration: Duration.zero,
      ).capture();
      expect(a.sttAvailable, isFalse);
      expect(a.message, contains('登录 Port'));
      expect(backend.calls, 0);
    });

    test(
      'unlock on Windows: right phrase + voiceprint match unlocks',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final backend = CountingBackend((_) => jsonResponse(lockJson()));
        final v = PortLockAudioVerifier(
          session: signedInStore(),
          httpClient: backend.client,
        );
        final c = GateVoiceLockController(
          session: mockLockSession(),
          hubSync: TestHub(),
          store: MemoryVoiceLockStore(),
          speech: PlatformVoiceLockSpeech(
            lockVerifier: v,
            windowsRecordDuration: Duration.zero,
          ),
          voiceprint: PortBackendVoiceprint(verifier: v),
        );
        await c.load();
        expect(await c.setPassphrase('今天天气真不错'), isNull);
        expect(c.isLocked, isTrue);
        final r = await c.listenAndUnlock();
        expect(r.status, UnlockStatus.unlocked);
        expect(r.voiceprint!.outcome, VoiceprintOutcome.matched);
        expect(r.message, contains('声纹均通过'));
        expect(c.isLocked, isFalse);
      },
    );

    test('unlock on Windows: voiceprint mismatch keeps it locked', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final backend = CountingBackend(
        (_) => jsonResponse(lockJson(vp: 'mismatched', vpOk: false)),
      );
      final v = PortLockAudioVerifier(
        session: signedInStore(),
        httpClient: backend.client,
      );
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: PlatformVoiceLockSpeech(
          lockVerifier: v,
          windowsRecordDuration: Duration.zero,
        ),
        voiceprint: PortBackendVoiceprint(verifier: v),
      );
      await c.load();
      await c.setPassphrase('今天天气真不错');
      final r = await c.listenAndUnlock();
      expect(r.status, UnlockStatus.voiceprintMismatch);
      expect(c.isLocked, isTrue);
    });

    test('unlock on Windows: wrong phrase stays locked', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final backend = CountingBackend(
        (_) => jsonResponse(lockJson(transcript: '完全不同的一句话')),
      );
      final v = PortLockAudioVerifier(
        session: signedInStore(),
        httpClient: backend.client,
      );
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: PlatformVoiceLockSpeech(
          lockVerifier: v,
          windowsRecordDuration: Duration.zero,
        ),
        voiceprint: PortBackendVoiceprint(verifier: v),
      );
      await c.load();
      await c.setPassphrase('今天天气真不错');
      final r = await c.listenAndUnlock();
      expect(r.unlocked, isFalse);
      expect(c.isLocked, isTrue);
    });
  });

  group('Windows kiosk follows lock state', () {
    const window = MethodChannel('vincham.port/window');
    final kiosk = <bool>[];

    setUp(() {
      kiosk.clear();
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(window, (call) async {
            if (call.method == 'setKioskLock') {
              kiosk.add((call.arguments as Map)['locked'] as bool);
              return true;
            }
            return null;
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(window, null);
    });

    testWidgets('kiosk on while locked, off after unlock', (tester) async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        voiceprint: const MatchedVoiceprint(),
      );
      await c.load();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => GateVoiceLockHost(
            controller: c,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: Text('gate')),
        ),
      );
      await tester.pumpAndSettle();
      expect(kiosk, isEmpty);

      await c.setPassphrase('今天天气真不错');
      await tester.pumpAndSettle();
      expect(c.isLocked, isTrue);
      expect(kiosk, [true]);

      final r = await c.unlockWithTranscript('今天天气真不错');
      expect(r.unlocked, isTrue);
      await tester.pumpAndSettle();
      expect(kiosk, [true, false]);

      c.lock();
      await tester.pumpAndSettle();
      expect(kiosk, [true, false, true]);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
