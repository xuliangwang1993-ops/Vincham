import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/gate_lock/passphrase_crypto.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/gate_lock/voice_lock_store.dart';
import 'package:soundtitle/gate_lock/voice_lock_voiceprint.dart';

import 'lock_fakes.dart';

class FakeSpeech implements VoiceLockSpeech {
  FakeSpeech(this.transcripts);
  final List<String?> transcripts;
  int calls = 0;
  bool available = true;

  @override
  String get description => 'fake';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    final t =
        transcripts[calls < transcripts.length
            ? calls
            : transcripts.length - 1];
    calls++;
    return SpokenAttempt(transcript: t, sttAvailable: available);
  }
}

class FakeVoiceprint implements VoiceLockVoiceprint {
  FakeVoiceprint(this.outcome);
  final VoiceprintOutcome outcome;

  @override
  Future<VoiceprintCheck> check(wavBytes, {String transcript = ''}) async =>
      VoiceprintCheck(outcome, 'fake ${outcome.name}', unlockGrant: 'fixture');
}

void main() {
  group('normalisation', () {
    test('lowercases, strips punctuation and collapses whitespace', () {
      expect(normalizePassphrase('  Open,   SESAME!  '), 'open sesame');
      expect(normalizePassphrase('芝麻，开门。'), '芝麻开门');
      expect(normalizePassphrase('芝麻 开门'), '芝麻开门');
      expect(normalizePassphrase('Ｏｐｅｎ　Ｓｅｓａｍｅ'), 'open sesame');
      expect(
        normalizePassphrase('Open sesame'),
        normalizePassphrase('open, sesame'),
      );
    });

    test('rejects digits-only and too-short phrases', () {
      expect(passphraseProblem('123456'), isNotNull);
      expect(passphraseProblem('abc'), isNotNull);
      expect(passphraseProblem('芝麻开门'), isNull);
      expect(passphraseProblem('open sesame'), isNull);
    });
  });

  group('hashing', () {
    test('PBKDF2-HMAC-SHA256 matches known vectors', () {
      String hex(List<int> b) =>
          b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
      expect(
        hex(pbkdf2HmacSha256('password'.codeUnits, 'salt'.codeUnits, 1, 32)),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
      expect(
        hex(pbkdf2HmacSha256('password'.codeUnits, 'salt'.codeUnits, 4096, 32)),
        'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
      );
    });

    test(
      'salted hash verifies normalised equivalents and hides the phrase',
      () {
        final stored = hashPassphrase('芝麻，开门！', iterations: 2000);
        expect(verifyPassphraseExact('芝麻开门', stored), isTrue);
        expect(verifyPassphraseExact('芝麻 开门', stored), isTrue);
        expect(verifyPassphraseExact('芝麻关门', stored), isFalse);
        expect(stored.hashB64.contains('芝麻'), isFalse);
        final again = hashPassphrase('芝麻开门', iterations: 2000);
        expect(again.saltB64 == stored.saltB64, isFalse);
        expect(again.hashB64 == stored.hashB64, isFalse);
      },
    );
  });

  group('fuzzy match', () {
    test('similarity is 1 for equal text and drops with edits', () {
      expect(passphraseSimilarity('open sesame', 'opensesame'), 1);
      expect(passphraseSimilarity('芝麻开门吧', '芝麻开门'), closeTo(0.8, 1e-9));
      expect(passphraseSimilarity('abcd', 'wxyz'), 0);
    });

    test('controller tolerates one inserted or dropped character', () async {
      final store = MemoryVoiceLockStore();
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: store,
        speech: FakeSpeech([null]),
      );
      await c.load();
      expect(await c.setPassphrase('今天天气真不错'), isNull);
      expect(c.matchHeard('今天天气真不错').exact, isTrue);
      expect(c.matchHeard('今天天气真不错啊').matched, isTrue); // inserted
      expect(c.matchHeard('今天气真不错').matched, isTrue); // dropped
      expect(c.matchHeard('明天要去上班了').matched, isFalse);
      expect(c.matchHeard('今天天气').matched, isFalse);
    });

    test('threshold of 1.0 requires an exact match', () async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: FakeSpeech([null]),
      );
      await c.load();
      await c.setPassphrase('今天天气真不错');
      await c.updateOptions(fuzzyThreshold: 1.0);
      expect(c.matchHeard('今天天气真不错啊').matched, isFalse);
      expect(c.matchHeard('今天天气真不错').matched, isTrue);
    });

    test('stored record never contains the plaintext phrase', () async {
      final store = MemoryVoiceLockStore();
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: store,
        speech: FakeSpeech([null]),
      );
      await c.load();
      await c.setPassphrase('芝麻开门吧朋友');
      expect(store.lastWrittenJson, isNotNull);
      expect(store.lastWrittenJson!.contains('芝麻'), isFalse);
      expect(store.lastWrittenJson!.contains('朋友'), isFalse);
    });
  });

  group('back-off', () {
    test('increases exponentially after free attempts and is capped', () {
      const b = UnlockBackoff();
      expect(b.delayAfter(1), Duration.zero);
      expect(b.delayAfter(2), Duration.zero);
      expect(b.delayAfter(3), const Duration(seconds: 5));
      expect(b.delayAfter(4), const Duration(seconds: 10));
      expect(b.delayAfter(5), const Duration(seconds: 20));
      expect(b.delayAfter(40), const Duration(minutes: 15));
    });

    test(
      'failed attempts trigger back-off that blocks further tries',
      () async {
        var now = DateTime(2026, 12, 29, 12);
        final speech = FakeSpeech(['完全不对的话']);
        final c = GateVoiceLockController(
          session: mockLockSession(),
          hubSync: TestHub(),
          store: MemoryVoiceLockStore(),
          speech: speech,
          clock: () => now,
        );
        await c.load();
        await c.setPassphrase('今天天气真不错');
        c.lock();
        for (var i = 0; i < 3; i++) {
          final r = await c.listenAndUnlock();
          expect(r.unlocked, isFalse);
        }
        expect(c.backoffRemaining, const Duration(seconds: 5));
        final blocked = await c.listenAndUnlock();
        expect(blocked.status, UnlockStatus.backedOff);
        expect(speech.calls, 3);
        now = now.add(const Duration(seconds: 6));
        expect(c.backoffRemaining, Duration.zero);
      },
    );
  });

  group('unlock decisions', () {
    test(
      'required voiceprint unavailable stays locked even with a grant',
      () async {
        final c = GateVoiceLockController(
          session: mockLockSession(),
          hubSync: TestHub(),
          store: MemoryVoiceLockStore(),
          speech: FakeSpeech(['今天天气真不错']),
          voiceprint: FakeVoiceprint(VoiceprintOutcome.unavailable),
        );
        await c.load();
        await c.setPassphrase('今天天气真不错');
        expect(c.isLocked, isTrue);
        final r = await c.listenAndUnlock();
        expect(r.unlocked, isFalse);
        expect(r.voiceprint!.outcome, VoiceprintOutcome.unavailable);
        expect(r.message, contains('声纹不可用'));
        expect(c.isLocked, isTrue);
      },
    );

    test('voiceprint mismatch keeps gate locked', () async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: FakeSpeech(['今天天气真不错']),
        voiceprint: FakeVoiceprint(VoiceprintOutcome.mismatched),
      );
      await c.load();
      await c.setPassphrase('今天天气真不错');
      final r = await c.listenAndUnlock();
      expect(r.status, UnlockStatus.voiceprintMismatch);
      expect(c.isLocked, isTrue);
    });

    test('turning the lock off requires the current phrase', () async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: FakeSpeech([null]),
      );
      await c.load();
      await c.setPassphrase('今天天气真不错');
      expect(await c.disable('不对的口令内容'), isNotNull);
      expect(c.isEnabled, isTrue);
      expect(await c.disable('今天天气真不错'), isNull);
      expect(c.isEnabled, isFalse);
      expect(c.isLocked, isFalse);
    });

    test('lockedChanges stream reports lock state', () async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        speech: FakeSpeech(['今天天气真不错']),
        voiceprint: FakeVoiceprint(VoiceprintOutcome.matched),
      );
      await c.load();
      final events = <bool>[];
      final sub = c.lockedChanges.listen(events.add);
      await c.setPassphrase('今天天气真不错');
      c.lock();
      await c.listenAndUnlock();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(events, [true, false]);
    });
  });
}
