import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/gate_lock/voice_lock_store.dart';
import 'package:soundtitle/gate_lock/voice_lock_voiceprint.dart';
import 'package:soundtitle/port/port_lock_verify.dart';
import 'package:soundtitle/services/gate_hub_client.dart';

import 'lock_fakes.dart';

class _MemStore implements VoiceLockStore {
  VoiceLockRecord _rec = const VoiceLockRecord(enabled: false);
  @override
  Future<VoiceLockRecord> read() async => _rec;
  @override
  Future<void> write(VoiceLockRecord record) async => _rec = record;
  @override
  String get description => 'mem';
}

class _StubSpeech implements VoiceLockSpeech {
  _StubSpeech(this.attempt);
  SpokenAttempt attempt;
  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async => attempt;
  @override
  String get description => 'stub';
}

class _StubVoiceprint implements VoiceLockVoiceprint {
  _StubVoiceprint(this.result);
  VoiceprintCheck result;
  @override
  Future<VoiceprintCheck> check(
    Uint8List? wavBytes, {
    String transcript = '',
  }) async => result;
}

class _FakeHubSync implements GateHubLockSync {
  final List<String> engagedReasons = [];
  final List<String> releasedGrants = [];

  @override
  Future<void> engageLock({required String reason}) async {
    engagedReasons.add(reason);
  }

  @override
  Future<bool> releaseLock({required String unlockGrant}) async {
    releasedGrants.add(unlockGrant);
    return true;
  }
}

void main() {
  test(
    'GateHubClient uses /gatehub/ on native and attaches dynamic bearer token',
    () async {
      expect(
        GateHubClient.defaultBaseUri().toString(),
        'https://omb.x-connect.ai/gatehub/',
      );
      String? seenAuth;
      final mock = MockClient((req) async {
        seenAuth = req.headers['Authorization'];
        if (req.url.path.endsWith('/api/lock') && req.method == 'POST') {
          return http.Response(
            jsonEncode({'ok': true, 'locked': true, 'reason': 'startup'}),
            200,
          );
        }
        if (req.url.path.endsWith('/api/unlock') && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['unlock_grant'], 'signed.grant');
          return http.Response(
            jsonEncode({
              'ok': true,
              'locked': false,
              'unlock_vp_status': 'matched',
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/api/voice/resolve')) {
          return http.Response(
            jsonEncode({
              'ok': false,
              'locked': true,
              'error': 'gate_locked',
              'message': 'Gate 声音锁已锁定，已拦截语音指令转发',
            }),
            423,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(jsonEncode({'ok': true, 'apps': []}), 200);
      });

      final client = GateHubClient(
        client: mock,
        baseUri: Uri.parse('https://omb.x-connect.ai/gatehub/'),
        tokenProvider: () => 'port-session-abc',
      );

      final locked = await client.engageLock(reason: 'startup');
      expect(locked.locked, isTrue);
      expect(seenAuth, 'Bearer port-session-abc');

      await expectLater(
        client.resolveVoice('打开服务'),
        throwsA(
          isA<GateHubException>()
              .having((e) => e.statusCode, 'statusCode', 423)
              .having((e) => e.locked, 'locked', isTrue),
        ),
      );

      final unlocked = await client.releaseLock(unlockGrant: 'signed.grant');
      expect(unlocked.locked, isFalse);
      expect(unlocked.unlockVpStatus, 'matched');
    },
  );

  test('PortLockVerifyResult parses unlock_grant and voiceprintFromLockResult forwards it only when allowed', () {
    final matched = PortLockVerifyResult.fromJson(200, {
      'ok': true,
      'stt_ok': true,
      'transcript': '芝麻开门',
      'voiceprint_status': 'matched',
      'voiceprint_ok': true,
      'unlock_grant': 'grant-token-1',
      'unlock_grant_vp_status': 'matched',
    });
    expect(matched.unlockGrant, 'grant-token-1');
    final vpOk = voiceprintFromLockResult(matched);
    expect(vpOk.outcome, VoiceprintOutcome.matched);
    expect(vpOk.unlockGrant, 'grant-token-1');

    final mismatched = PortLockVerifyResult.fromJson(200, {
      'ok': true,
      'stt_ok': true,
      'transcript': '芝麻开门',
      'voiceprint_status': 'mismatched',
      'voiceprint_ok': false,
      'unlock_grant': 'should-not-forward',
    });
    final vpBad = voiceprintFromLockResult(mismatched);
    expect(vpBad.outcome, VoiceprintOutcome.mismatched);
    expect(vpBad.unlockGrant, isNull);
  });

  test('GateVoiceLockController syncs engageLock and signed releaseLock to Gate Hub', () async {
    final sync = _FakeHubSync();
    final ctrl = GateVoiceLockController(
      session: mockLockSession(),
      store: _MemStore(),
      speech: _StubSpeech(const SpokenAttempt(transcript: '芝麻开门')),
      voiceprint: _StubVoiceprint(
        const VoiceprintCheck(
          VoiceprintOutcome.matched,
          'ok',
          unlockGrant: 'signed-grant-xyz',
        ),
      ),
      hubSync: sync,
    );

    final err = await ctrl.setPassphrase('芝麻开门');
    expect(err, isNull);
    expect(ctrl.isLocked, isTrue);
    expect(sync.engagedReasons, contains('passphrase_set'));

    final res = await ctrl.listenAndUnlock();
    expect(res.unlocked, isTrue);
    expect(sync.releasedGrants, ['signed-grant-xyz']);

    ctrl.onAppBackgrounded();
    expect(ctrl.isLocked, isTrue);
    expect(sync.engagedReasons, contains('pause'));
  });
  test('Port confirms set and clear before local changes', () async {
    final requests = <http.Request>[];
    var status = 401;
    final session = mockLockSession(
      MockClient((r) async {
        requests.add(r);
        return http.Response(
          jsonEncode({'ok': true, 'configured': r.method == 'POST'}),
          status,
        );
      }),
    );
    final c = GateVoiceLockController(
      store: _MemStore(),
      session: session,
      hubSync: TestHub(),
    );
    addTearDown(c.dispose);
    await c.load();
    const sample = '芝麻开门';
    expect(await c.setPassphrase(sample), isNotNull);
    expect(c.isEnabled, isFalse);
    status = 200;
    expect(await c.setPassphrase(sample), isNull);
    final r = requests.last;
    expect(r.url.path, '/port/api/lock/passphrase');
    expect(r.headers['Authorization'] == 'Bearer fixture', isTrue);
    expect(r.body.contains(sample), isFalse);
    final body = jsonDecode(r.body) as Map;
    expect(body['hash'] == c.record.hashB64, isTrue);
    expect(body['salt'] == c.record.saltB64, isTrue);
    expect(body['phrase_length'], 4);
    status = 500;
    expect(await c.disable(sample), isNotNull);
    expect(c.isLocked, isTrue);
    expect(c.isEnabled, isTrue);
    status = 200;
    expect(await c.disable(sample), isNull);
    expect(requests.last.method, 'DELETE');
    expect(c.isEnabled, isFalse);
  });
  for (final grant in ['', 'fixture']) {
    test(
      grant.isEmpty ? 'missing grant keeps lock' : 'Hub rejection keeps lock',
      () async {
        final c = GateVoiceLockController(
          store: _MemStore(),
          session: mockLockSession(),
          hubSync: TestHub(allow: grant.isEmpty),
          voiceprint: _StubVoiceprint(
            VoiceprintCheck(
              VoiceprintOutcome.matched,
              'ok',
              unlockGrant: grant,
            ),
          ),
        );
        addTearDown(c.dispose);
        await c.load();
        await c.updateOptions(requireVoiceprint: false);
        expect(await c.setPassphrase('芝麻开门'), isNull);
        expect((await c.unlockWithTranscript('芝麻开门')).unlocked, isFalse);
        expect(c.isLocked, isTrue);
      },
    );
  }
}
