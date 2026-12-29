import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Normalisation, salted hashing, fuzzy matching and back-off for the gate
/// spoken-passphrase lock. Pure Dart so it is unit-testable everywhere.

/// Normalises a spoken or typed passphrase so that case, punctuation,
/// whitespace and full-width forms never decide a match.
///
/// - Unicode compatibility folding for full-width ASCII and ideographic space.
/// - Lower-cases Latin letters.
/// - Drops every punctuation and symbol character.
/// - Removes whitespace between CJK characters, keeps single spaces between
///   Latin words (STT spacing differences are handled again by fuzzy match).
String normalizePassphrase(String input) {
  final folded = StringBuffer();
  for (final rune in input.runes) {
    var r = rune;
    if (r >= 0xFF01 && r <= 0xFF5E) r -= 0xFEE0;
    if (r == 0x3000) r = 0x20;
    folded.writeCharCode(r);
  }
  final lower = folded.toString().toLowerCase();
  final kept = StringBuffer();
  for (final rune in lower.runes) {
    final ch = String.fromCharCode(rune);
    if (_isSpace(rune)) {
      kept.write(' ');
    } else if (_isPunctuationOrSymbol(rune, ch)) {
      // Drop punctuation entirely: "芝麻，开门" == "芝麻开门".
    } else {
      kept.write(ch);
    }
  }
  final collapsed = kept.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  // Remove spaces adjacent to CJK characters.
  final out = StringBuffer();
  final chars = collapsed.runes.toList();
  for (var i = 0; i < chars.length; i++) {
    if (chars[i] == 0x20) {
      final prev = i > 0 ? chars[i - 1] : -1;
      final next = i + 1 < chars.length ? chars[i + 1] : -1;
      if (_isCjk(prev) || _isCjk(next)) continue;
    }
    out.writeCharCode(chars[i]);
  }
  return out.toString();
}

bool _isSpace(int r) =>
    r == 0x20 || r == 0x09 || r == 0x0A || r == 0x0D || r == 0xA0;

final RegExp _punct = RegExp(r'[\p{P}\p{S}]', unicode: true);

bool _isPunctuationOrSymbol(int rune, String ch) => _punct.hasMatch(ch);

bool _isCjk(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) ||
    (r >= 0x3400 && r <= 0x4DBF) ||
    (r >= 0xF900 && r <= 0xFAFF) ||
    (r >= 0x3040 && r <= 0x30FF) ||
    (r >= 0xAC00 && r <= 0xD7AF);

/// Minimum normalised length accepted when setting a passphrase.
const int minPassphraseLength = 4;

/// Why a candidate passphrase cannot be used, or null when acceptable.
String? passphraseProblem(String raw) {
  final n = normalizePassphrase(raw);
  if (n.isEmpty) return '没有识别到内容';
  final compact = n.replaceAll(' ', '');
  if (compact.runes.length < minPassphraseLength) {
    return '口令太短，至少 $minPassphraseLength 个字或字母';
  }
  if (RegExp(r'^[0-9]+$').hasMatch(compact)) {
    return '请使用一句话作为口令，不要只用数字';
  }
  return null;
}

/// Salted PBKDF2-HMAC-SHA256 record. Never contains the phrase itself.
class PassphraseHash {
  const PassphraseHash({
    required this.saltB64,
    required this.hashB64,
    required this.iterations,
  });

  final String saltB64;
  final String hashB64;
  final int iterations;

  static const int defaultIterations = 60000;
  static const int saltLength = 16;
  static const int keyLength = 32;

  Map<String, Object?> toJson() => {
    'salt': saltB64,
    'hash': hashB64,
    'iterations': iterations,
    'kdf': 'PBKDF2-HMAC-SHA256',
  };

  static PassphraseHash? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final salt = raw['salt'];
    final hash = raw['hash'];
    final iterations = raw['iterations'];
    if (salt is! String || hash is! String || iterations is! int) return null;
    if (salt.isEmpty || hash.isEmpty || iterations < 1000) return null;
    return PassphraseHash(saltB64: salt, hashB64: hash, iterations: iterations);
  }
}

/// Creates a salted hash of the *normalised* [phrase].
PassphraseHash hashPassphrase(
  String phrase, {
  int iterations = PassphraseHash.defaultIterations,
  List<int>? salt,
}) {
  final normalized = normalizePassphrase(phrase);
  if (normalized.isEmpty) {
    throw ArgumentError.value(phrase, 'phrase', 'empty after normalisation');
  }
  final saltBytes = salt ?? _randomBytes(PassphraseHash.saltLength);
  final key = pbkdf2HmacSha256(
    utf8.encode(normalized),
    saltBytes,
    iterations,
    PassphraseHash.keyLength,
  );
  return PassphraseHash(
    saltB64: base64Encode(saltBytes),
    hashB64: base64Encode(key),
    iterations: iterations,
  );
}

/// Exact check: hashes the normalised [candidate] with the stored salt.
bool verifyPassphraseExact(String candidate, PassphraseHash stored) {
  final normalized = normalizePassphrase(candidate);
  if (normalized.isEmpty) return false;
  final key = pbkdf2HmacSha256(
    utf8.encode(normalized),
    base64Decode(stored.saltB64),
    stored.iterations,
    PassphraseHash.keyLength,
  );
  return constantTimeEquals(key, base64Decode(stored.hashB64));
}

List<int> _randomBytes(int length) {
  final random = Random.secure();
  return List<int>.generate(length, (_) => random.nextInt(256));
}

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// PBKDF2 with HMAC-SHA256 (RFC 8018).
Uint8List pbkdf2HmacSha256(
  List<int> password,
  List<int> salt,
  int iterations,
  int keyLength,
) {
  final hmac = Hmac(sha256, password);
  final out = BytesBuilder();
  var block = 1;
  while (out.length < keyLength) {
    final blockIndex = ByteData(4)..setUint32(0, block);
    var u = hmac.convert([...salt, ...blockIndex.buffer.asUint8List()]).bytes;
    final t = List<int>.from(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.add(t);
    block++;
  }
  return Uint8List.fromList(out.toBytes().sublist(0, keyLength));
}

/// Similarity in [0, 1] between two *normalised* strings, based on
/// Levenshtein distance: 1 - distance / max(length).
/// Spaces are ignored so STT word spacing never lowers the score.
double passphraseSimilarity(String a, String b) {
  final x = a.replaceAll(' ', '').runes.toList();
  final y = b.replaceAll(' ', '').runes.toList();
  if (x.isEmpty && y.isEmpty) return 1;
  if (x.isEmpty || y.isEmpty) return 0;
  final d = levenshtein(x, y);
  return 1 - d / max(x.length, y.length);
}

int levenshtein(List<int> a, List<int> b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = min(min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
    }
    prev = cur;
  }
  return prev[b.length];
}

/// Increasing back-off after failed unlock attempts.
///
/// The first [freeAttempts] failures are not delayed; afterwards the wait
/// doubles with every further failure, capped at [maxDelay].
class UnlockBackoff {
  const UnlockBackoff({
    this.freeAttempts = 2,
    this.baseDelay = const Duration(seconds: 5),
    this.maxDelay = const Duration(minutes: 15),
  });

  final int freeAttempts;
  final Duration baseDelay;
  final Duration maxDelay;

  /// Delay imposed after [failedAttempts] consecutive failures.
  Duration delayAfter(int failedAttempts) {
    if (failedAttempts <= freeAttempts) return Duration.zero;
    final exponent = failedAttempts - freeAttempts - 1;
    if (exponent > 30) return maxDelay;
    final ms = baseDelay.inMilliseconds * (1 << exponent);
    return ms >= maxDelay.inMilliseconds
        ? maxDelay
        : Duration(milliseconds: ms);
  }
}
