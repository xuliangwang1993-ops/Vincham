import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../port/port_session_store.dart';
import '../services/gate_hub_client.dart';
import 'passphrase_crypto.dart';
import 'voice_lock_speech.dart';
import 'voice_lock_store.dart';
import 'voice_lock_voiceprint.dart';

/// Synchronises local voice lock state with Gate Hub's server-side enforcement.
abstract class GateHubLockSync {
  Future<void> engageLock({required String reason});
  Future<bool> releaseLock({required String unlockGrant});
}

class DefaultGateHubLockSync implements GateHubLockSync {
  DefaultGateHubLockSync({this._hub});
  final GateHubClient? _hub;

  GateHubClient _client() => _hub ?? GateHubClient();

  bool get _canReachHub => kIsWeb || PortSessionStore.instance.isSignedIn;

  @override
  Future<void> engageLock({required String reason}) async {
    if (!kIsWeb) await PortSessionStore.instance.load();
    if (!_canReachHub) return;
    try {
      await _client().engageLock(reason: reason);
    } on Object {
      // Never block local lock if offline.
    }
  }

  @override
  Future<bool> releaseLock({required String unlockGrant}) async {
    if (!kIsWeb) await PortSessionStore.instance.load();
    if (!_canReachHub || unlockGrant.isEmpty) return false;
    try {
      final st = await _client().releaseLock(unlockGrant: unlockGrant);
      return !st.locked;
    } on Object {
      return false;
    }
  }
}

enum UnlockStatus {
  unlocked,
  wrongPhrase,
  nothingHeard,
  speechUnavailable,
  voiceprintMismatch,
  backedOff,
  notEnabled,
  busy,
}

class UnlockResult {
  const UnlockResult(
    this.status,
    this.message, {
    this.voiceprint,
    this.retryAfter = Duration.zero,
  });

  final UnlockStatus status;
  final String message;
  final VoiceprintCheck? voiceprint;
  final Duration retryAfter;

  bool get unlocked => status == UnlockStatus.unlocked;
}

/// Result of checking a heard phrase against the stored hashes.
class PhraseMatch {
  const PhraseMatch(this.matched, {this.exact = false, this.similarity});
  final bool matched;
  final bool exact;

  /// Only known when the reference text was available (setting a phrase).
  final double? similarity;
}

/// Gate spoken-passphrase lock state.
///
/// Exposes [isLocked] and notifies listeners (and [lockedChanges]) whenever
/// the lock state changes, so a platform shell (for example the Windows
/// desktop shell) can enter or leave a kiosk / always-on-top mode.
class GateVoiceLockController extends ChangeNotifier {
  GateVoiceLockController({
    VoiceLockStore? store,
    VoiceLockSpeech? speech,
    VoiceLockVoiceprint? voiceprint,
    GateHubLockSync? hubSync,
    PortSessionStore? session,
    this.backoff = const UnlockBackoff(),
    DateTime Function()? clock,
  }) : store = store ?? const PlatformVoiceLockStore(),
       speech = speech ?? const PlatformVoiceLockSpeech(),
       voiceprint = voiceprint ?? const PortBackendVoiceprint(),
       _session = session ?? PortSessionStore.instance,
       hubSync = hubSync ?? DefaultGateHubLockSync(),
       _clock = clock ?? DateTime.now;

  /// Shared instance used by the app shell and available to platform shells.
  static final GateVoiceLockController instance = GateVoiceLockController();

  final VoiceLockStore store;
  final VoiceLockSpeech speech;
  final VoiceLockVoiceprint voiceprint;
  final GateHubLockSync hubSync;
  final PortSessionStore _session;
  final UnlockBackoff backoff;
  final DateTime Function() _clock;

  VoiceLockRecord _record = const VoiceLockRecord(enabled: false);
  bool _loaded = false;
  bool _locked = false;
  bool _busy = false;
  Timer? _idleTimer;
  final StreamController<bool> _lockedChanges =
      StreamController<bool>.broadcast();

  VoiceLockRecord get record => _record;
  bool get isLoaded => _loaded;

  /// True when a passphrase is set and the lock is switched on.
  bool get isEnabled => _record.enabled && _record.hasPassphrase;

  /// True while gate is locked. Platform shells can watch this.
  bool get isLocked => _locked;

  bool get isBusy => _busy;

  Stream<bool> get lockedChanges => _lockedChanges.stream;

  Duration get idleTimeout => Duration(seconds: _record.idleTimeoutSeconds);

  double get fuzzyThreshold => _record.fuzzyThreshold;

  /// Remaining back-off, or zero.
  Duration get backoffRemaining {
    final left = _record.backoffUntilMs - _clock().millisecondsSinceEpoch;
    return left > 0 ? Duration(milliseconds: left) : Duration.zero;
  }

  Future<void> load() async {
    _record = await store.read();
    _loaded = true;
    _setLocked(isEnabled, reason: 'startup');
    notifyListeners();
  }

  void _setLocked(bool value, {String reason = 'manual'}) {
    if (_locked == value) return;
    _locked = value;
    if (!value) _restartIdleTimer();
    if (value) {
      _idleTimer?.cancel();
      unawaited(hubSync.engageLock(reason: reason));
    }
    _lockedChanges.add(value);
    notifyListeners();
  }

  Future<void> _save(VoiceLockRecord next) async {
    await store.write(next);
    _record = next;
  }

  // ------------------------------------------------------------ matching

  /// Checks [heard] against the stored record without needing the phrase.
  ///
  /// A hash cannot be compared fuzzily, so tolerance for small STT
  /// differences is hash-based:
  /// - exact hash of the normalised text;
  /// - one inserted character: hash of the heard text with one character
  ///   removed equals the stored hash;
  /// - one dropped character: hash of the heard text equals one of the
  ///   stored hashes of the phrase with one character removed.
  /// One-character tolerance is only allowed when it still meets the
  /// configured similarity threshold.
  PhraseMatch matchHeard(String heard) {
    final n = normalizePassphrase(heard).replaceAll(' ', '');
    if (n.isEmpty || !_record.hasPassphrase) return const PhraseMatch(false);
    final stored = PassphraseHash(
      saltB64: _record.saltB64,
      hashB64: _record.hashB64,
      iterations: _record.iterations,
    );
    if (verifyPassphraseExact(n, stored)) {
      return const PhraseMatch(true, exact: true, similarity: 1);
    }
    final threshold = _record.fuzzyThreshold;
    if (threshold >= 1.0) return const PhraseMatch(false);
    final chars = n.runes.toList();
    final refLen = max(_record.phraseLength, 1);

    // Heard text has one extra character.
    final simInserted = 1 - 1 / max(chars.length, refLen);
    if (chars.length >= 2 && simInserted >= threshold) {
      for (var i = 0; i < chars.length; i++) {
        final variant = String.fromCharCodes([
          ...chars.sublist(0, i),
          ...chars.sublist(i + 1),
        ]);
        if (verifyPassphraseExact(variant, stored)) {
          return PhraseMatch(true, similarity: simInserted);
        }
      }
    }

    // Heard text dropped one character.
    final simDropped = 1 - 1 / max(chars.length, refLen);
    if (simDropped >= threshold) {
      final salt = base64Decode(_record.saltB64);
      final key = pbkdf2HmacSha256(
        utf8.encode(n),
        salt,
        _record.iterations,
        PassphraseHash.keyLength,
      );
      for (final h in _record.deletionHashesB64) {
        if (constantTimeEquals(key, base64Decode(h))) {
          return PhraseMatch(true, similarity: simDropped);
        }
      }
    }
    return const PhraseMatch(false);
  }

  // ------------------------------------------------------------ settings

  /// Sets or changes the spoken passphrase. When a passphrase already
  /// exists, [currentPhrase] must match it.
  Future<String?> setPassphrase(
    String newPhrase, {
    String? currentPhrase,
  }) async {
    final problem = passphraseProblem(newPhrase);
    if (problem != null) return problem;
    if (_record.hasPassphrase) {
      if (currentPhrase == null || !matchHeard(currentPhrase).matched) {
        return '当前口令不正确';
      }
    }
    final normalized = normalizePassphrase(newPhrase).replaceAll(' ', '');
    final salt = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final main = hashPassphrase(normalized, salt: salt);
    final chars = normalized.runes.toList();
    final deletions = <String>[];
    // Only keep deletion hashes when dropping one character still satisfies
    // the threshold at unlock time; storing them is harmless otherwise.
    if (chars.length >= minPassphraseLength + 1) {
      for (var i = 0; i < chars.length; i++) {
        final variant = String.fromCharCodes([
          ...chars.sublist(0, i),
          ...chars.sublist(i + 1),
        ]);
        deletions.add(hashPassphrase(variant, salt: salt).hashB64);
      }
    }
    final next = _record.copyWith(
      enabled: true,
      saltB64: main.saltB64,
      hashB64: main.hashB64,
      iterations: main.iterations,
      deletionHashesB64: deletions,
      phraseLength: chars.length,
      failedAttempts: 0,
      backoffUntilMs: 0,
    );
    final error = await _syncSettings(next);
    if (error != null) return error;
    _setLocked(true, reason: 'passphrase_set');
    notifyListeners();
    return null;
  }

  /// Turns the lock off. Requires the current phrase to have been read.
  Future<String?> disable(String currentPhrase) async {
    if (!_record.hasPassphrase) return '尚未设置口令';
    if (!matchHeard(currentPhrase).matched) return '当前口令不正确';
    final error = await _syncSettings(
      const VoiceLockRecord(enabled: false).copyWith(
        fuzzyThreshold: _record.fuzzyThreshold,
        idleTimeoutSeconds: _record.idleTimeoutSeconds,
        requireVoiceprint: _record.requireVoiceprint,
      ),
    );
    if (error != null) return error;
    _setLocked(false);
    notifyListeners();
    return null;
  }

  Future<String?> _syncSettings(VoiceLockRecord next) async {
    if (_busy) return '正在处理，请稍后再试';
    _busy = true;
    notifyListeners();
    try {
      await _session.load();
      if (!_session.isSignedIn) return '请先登录 Port';
      final client = _session.client;
      final confirmed = next.enabled
          ? await client.syncGateVerifier(
              salt: next.saltB64,
              hash: next.hashB64,
              iterations: next.iterations,
              phraseLength: next.phraseLength,
              threshold: next.fuzzyThreshold,
              deletionHashes: next.deletionHashesB64,
            )
          : await client.clearGateVerifier();
      if (!confirmed) return 'Port 未确认，请检查会话后重试';
      await _save(next);
      return null;
    } on Object {
      return '口令同步未确认，请重试';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> updateOptions({
    double? fuzzyThreshold,
    int? idleTimeoutSeconds,
    bool? requireVoiceprint,
  }) async {
    if (_busy) return;
    await _save(
      _record.copyWith(
        fuzzyThreshold: fuzzyThreshold?.clamp(0.6, 1.0),
        idleTimeoutSeconds: idleTimeoutSeconds,
        requireVoiceprint: requireVoiceprint,
      ),
    );
    if (!_locked) _restartIdleTimer();
    notifyListeners();
  }

  // ------------------------------------------------------------ locking

  /// Locks gate if the lock is enabled.
  void lock({String reason = 'manual'}) {
    if (isEnabled) _setLocked(true, reason: reason);
  }

  /// Called on app pause / resume.
  void onAppBackgrounded() => lock(reason: 'pause');
  void onAppResumed() => lock(reason: 'resume');

  /// Records user activity while unlocked, restarting the idle timer.
  void noteActivity() {
    if (!_locked) _restartIdleTimer();
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    if (!isEnabled || _record.idleTimeoutSeconds <= 0) return;
    _idleTimer = Timer(idleTimeout, () => lock(reason: 'idle'));
  }

  /// Listens once and tries to unlock with what was heard.
  Future<UnlockResult> listenAndUnlock() async {
    if (!isEnabled) {
      return const UnlockResult(UnlockStatus.notEnabled, '未开启声音锁');
    }
    if (_busy) return const UnlockResult(UnlockStatus.busy, '正在处理');
    final wait = backoffRemaining;
    if (wait > Duration.zero) {
      return UnlockResult(
        UnlockStatus.backedOff,
        '尝试次数过多，请 ${wait.inSeconds + 1} 秒后再试',
        retryAfter: wait,
      );
    }
    _busy = true;
    notifyListeners();
    try {
      final attempt = await speech.capture();
      if (!attempt.sttAvailable) {
        return UnlockResult(
          UnlockStatus.speechUnavailable,
          attempt.message.isEmpty ? '此平台无法识别语音，保持锁定' : attempt.message,
        );
      }
      final heard = attempt.transcript?.trim() ?? '';
      if (heard.isEmpty) {
        return UnlockResult(
          UnlockStatus.nothingHeard,
          attempt.message.isEmpty ? '没有听清，请再读一次口令' : attempt.message,
        );
      }
      return await _evaluate(heard, attempt);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Evaluates an already transcribed phrase (used by [listenAndUnlock]).
  Future<UnlockResult> unlockWithTranscript(
    String heard, {
    SpokenAttempt? attempt,
  }) => _evaluate(heard, attempt ?? SpokenAttempt(transcript: heard));

  Future<UnlockResult> _evaluate(String heard, SpokenAttempt attempt) async {
    final match = matchHeard(heard);
    if (!match.matched) {
      return _registerFailure('口令不对，请再试一次');
    }

    final vp = await voiceprint.check(attempt.wavBytes, transcript: heard);
    if (vp.outcome == VoiceprintOutcome.mismatched ||
        (_record.requireVoiceprint &&
            vp.outcome != VoiceprintOutcome.matched)) {
      final mismatch = vp.outcome == VoiceprintOutcome.mismatched;
      final failure = await _registerFailure(
        mismatch ? '声纹不匹配，未开锁' : '声纹不可用，保持锁定',
      );
      return UnlockResult(
        mismatch
            ? UnlockStatus.voiceprintMismatch
            : UnlockStatus.speechUnavailable,
        failure.message,
        voiceprint: vp,
        retryAfter: failure.retryAfter,
      );
    }
    final grant = vp.unlockGrant ?? '';
    if (grant.isEmpty || !await hubSync.releaseLock(unlockGrant: grant)) {
      return const UnlockResult(UnlockStatus.speechUnavailable, '服务端未确认解锁，请重试');
    }
    await _save(_record.copyWith(failedAttempts: 0, backoffUntilMs: 0));
    _setLocked(false);
    return UnlockResult(
      UnlockStatus.unlocked,
      vp.outcome == VoiceprintOutcome.matched
          ? '已开锁（口令与声纹均通过）'
          : '已开锁（Port 已核对口令）',
      voiceprint: vp,
    );
  }

  Future<UnlockResult> _registerFailure(String message) async {
    final failures = _record.failedAttempts + 1;
    final delay = backoff.delayAfter(failures);
    await _save(
      _record.copyWith(
        failedAttempts: failures,
        backoffUntilMs: delay > Duration.zero
            ? _clock().add(delay).millisecondsSinceEpoch
            : 0,
      ),
    );
    notifyListeners();
    return UnlockResult(
      UnlockStatus.wrongPhrase,
      delay > Duration.zero
          ? '$message。已连续失败 $failures 次，请 ${delay.inSeconds} 秒后再试'
          : message,
      retryAfter: delay,
    );
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _lockedChanges.close();
    super.dispose();
  }
}
