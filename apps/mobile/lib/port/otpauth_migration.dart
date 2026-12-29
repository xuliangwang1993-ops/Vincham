import 'dart:convert';
import 'dart:typed_data';

/// Decoded OTP account from otpauth:// or Google Authenticator otpauth-migration://.
class ImportedOtpAccount {
  const ImportedOtpAccount({
    required this.issuer,
    required this.accountName,
    required this.secretBase32,
    this.digits = 6,
    this.period = 30,
    this.algorithm = 'SHA1',
  });

  final String issuer;
  final String accountName;
  final String secretBase32;
  final int digits;
  final int period;
  final String algorithm;

  String toOtpAuthUri() {
    final label = issuer.isNotEmpty && !accountName.startsWith('$issuer:')
        ? '$issuer:$accountName'
        : accountName;
    final params = <String, String>{
      'secret': secretBase32,
      if (issuer.isNotEmpty) 'issuer': issuer,
      'algorithm': algorithm,
      'digits': digits.toString(),
      'period': period.toString(),
    };
    return Uri(
      scheme: 'otpauth',
      host: 'totp',
      path: '/$label',
      queryParameters: params,
    ).toString();
  }
}

class OtpAuthCodec {
  static const String _b32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static String encodeBase32(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    final out = StringBuffer();
    int buffer = 0;
    int bitsLeft = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | (b & 0xff);
      bitsLeft += 8;
      while (bitsLeft >= 5) {
        final idx = (buffer >> (bitsLeft - 5)) & 0x1f;
        out.write(_b32Alphabet[idx]);
        bitsLeft -= 5;
      }
    }
    if (bitsLeft > 0) {
      final idx = (buffer << (5 - bitsLeft)) & 0x1f;
      out.write(_b32Alphabet[idx]);
    }
    return out.toString();
  }

  static Uint8List decodeBase32(String input) {
    final cleaned = input.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');
    if (cleaned.isEmpty) return Uint8List(0);
    final out = <int>[];
    int buffer = 0;
    int bitsLeft = 0;
    for (int i = 0; i < cleaned.length; i++) {
      final val = _b32Alphabet.indexOf(cleaned[i]);
      if (val < 0) continue;
      buffer = (buffer << 5) | val;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        out.add((buffer >> (bitsLeft - 8)) & 0xff);
        bitsLeft -= 8;
      }
    }
    return Uint8List.fromList(out);
  }

  /// Parses either a single otpauth://totp/... URI or a Google Authenticator
  /// otpauth-migration://offline?data=... batch export URI.
  static List<ImportedOtpAccount> parseAny(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return const [];
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'otpauth-migration') {
      return decodeGoogleMigrationUri(uri);
    }
    if (scheme == 'otpauth') {
      final single = parseOtpAuthUri(uri);
      return single == null ? const [] : [single];
    }
    return const [];
  }

  static ImportedOtpAccount? parseOtpAuthUri(Uri uri) {
    if (uri.scheme.toLowerCase() != 'otpauth') return null;
    final secret = (uri.queryParameters['secret'] ?? '')
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z2-7]'), '');
    if (secret.isEmpty) return null;
    final rawLabel = Uri.decodeComponent(
      uri.path.replaceFirst(RegExp(r'^/+'), ''),
    );
    String issuer = uri.queryParameters['issuer'] ?? '';
    String account = rawLabel;
    if (rawLabel.contains(':')) {
      final parts = rawLabel.split(':');
      if (issuer.isEmpty) issuer = parts.first.trim();
      account = parts.sublist(1).join(':').trim();
    }
    final digits = int.tryParse(uri.queryParameters['digits'] ?? '6') ?? 6;
    final period = int.tryParse(uri.queryParameters['period'] ?? '30') ?? 30;
    final alg = (uri.queryParameters['algorithm'] ?? 'SHA1').toUpperCase();
    return ImportedOtpAccount(
      issuer: issuer,
      accountName: account.isEmpty ? 'Account' : account,
      secretBase32: secret,
      digits: digits == 8 ? 8 : 6,
      period: period > 0 ? period : 30,
      algorithm: alg,
    );
  }

  /// Decodes Google Authenticator's protobuf MigrationPayload from
  /// `otpauth-migration://offline?data=<base64>`.
  static List<ImportedOtpAccount> decodeGoogleMigrationUri(Uri uri) {
    final dataParam = uri.queryParameters['data'];
    if (dataParam == null || dataParam.isEmpty) return const [];
    var b64 = dataParam
        .replaceAll(' ', '+')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    final rem = b64.length % 4;
    if (rem != 0) b64 += '=' * (4 - rem);
    final Uint8List bytes;
    try {
      bytes = base64.decode(b64);
    } on FormatException {
      return const [];
    }
    return decodeMigrationPayloadBytes(bytes);
  }

  static List<ImportedOtpAccount> decodeMigrationPayloadBytes(Uint8List bytes) {
    final accounts = <ImportedOtpAccount>[];
    int pos = 0;
    while (pos < bytes.length) {
      final tagRes = _readVarint(bytes, pos);
      if (tagRes == null) break;
      final tag = tagRes.$1;
      pos = tagRes.$2;
      final fieldNum = tag >> 3;
      final wireType = tag & 0x07;

      if (wireType == 2) {
        final lenRes = _readVarint(bytes, pos);
        if (lenRes == null) break;
        final len = lenRes.$1;
        pos = lenRes.$2;
        if (pos + len > bytes.length) break;
        final sub = Uint8List.sublistView(bytes, pos, pos + len);
        pos += len;
        if (fieldNum == 1) {
          final parsed = _decodeOtpParameters(sub);
          if (parsed != null) accounts.add(parsed);
        }
      } else if (wireType == 0) {
        final skip = _readVarint(bytes, pos);
        if (skip == null) break;
        pos = skip.$2;
      } else if (wireType == 1) {
        pos += 8;
      } else if (wireType == 5) {
        pos += 4;
      } else {
        break;
      }
    }
    return accounts;
  }

  static ImportedOtpAccount? _decodeOtpParameters(Uint8List bytes) {
    Uint8List secret = Uint8List(0);
    String name = '';
    String issuer = '';
    int algorithmEnum = 1;
    int digitsEnum = 1;
    int typeEnum = 2;

    int pos = 0;
    while (pos < bytes.length) {
      final tagRes = _readVarint(bytes, pos);
      if (tagRes == null) break;
      final tag = tagRes.$1;
      pos = tagRes.$2;
      final fieldNum = tag >> 3;
      final wireType = tag & 0x07;

      if (wireType == 2) {
        final lenRes = _readVarint(bytes, pos);
        if (lenRes == null) break;
        final len = lenRes.$1;
        pos = lenRes.$2;
        if (pos + len > bytes.length) break;
        final sub = Uint8List.sublistView(bytes, pos, pos + len);
        pos += len;
        if (fieldNum == 1) {
          secret = Uint8List.fromList(sub);
        } else if (fieldNum == 2) {
          name = utf8.decode(sub, allowMalformed: true);
        } else if (fieldNum == 3) {
          issuer = utf8.decode(sub, allowMalformed: true);
        }
      } else if (wireType == 0) {
        final valRes = _readVarint(bytes, pos);
        if (valRes == null) break;
        final val = valRes.$1;
        pos = valRes.$2;
        if (fieldNum == 4) algorithmEnum = val;
        if (fieldNum == 5) digitsEnum = val;
        if (fieldNum == 6) typeEnum = val;
      } else if (wireType == 1) {
        pos += 8;
      } else if (wireType == 5) {
        pos += 4;
      } else {
        break;
      }
    }

    if (secret.isEmpty || typeEnum == 1) {
      return null;
    }

    final alg = switch (algorithmEnum) {
      2 => 'SHA256',
      3 => 'SHA512',
      _ => 'SHA1',
    };
    final digits = digitsEnum == 2 ? 8 : 6;
    if (issuer.isEmpty && name.contains(':')) {
      final parts = name.split(':');
      issuer = parts.first.trim();
      name = parts.sublist(1).join(':').trim();
    }

    return ImportedOtpAccount(
      issuer: issuer,
      accountName: name.isEmpty ? 'Imported Account' : name,
      secretBase32: encodeBase32(secret),
      digits: digits,
      algorithm: alg,
    );
  }

  static (int, int)? _readVarint(Uint8List bytes, int start) {
    int result = 0;
    int shift = 0;
    int pos = start;
    while (pos < bytes.length && shift < 64) {
      final b = bytes[pos++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) {
        return (result, pos);
      }
      shift += 7;
    }
    return null;
  }
}

/// Pure-Dart RFC 6238 TOTP generator (HMAC-SHA1) for offline preview and tests.
class DartTotpEngine {
  static String generate(
    String secretBase32, {
    int? timestampSeconds,
    int period = 30,
    int digits = 6,
  }) {
    final key = OtpAuthCodec.decodeBase32(secretBase32);
    if (key.isEmpty) return '';
    final nowSec =
        timestampSeconds ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final counter = nowSec ~/ period;
    final msg = Uint8List(8);
    int c = counter;
    for (int i = 7; i >= 0; i--) {
      msg[i] = c & 0xff;
      c >>= 8;
    }
    final hash = _hmacSha1(key, msg);
    final offset = hash[hash.length - 1] & 0x0f;
    final binary =
        ((hash[offset] & 0x7f) << 24) |
        ((hash[offset + 1] & 0xff) << 16) |
        ((hash[offset + 2] & 0xff) << 8) |
        (hash[offset + 3] & 0xff);
    int mod = 1;
    for (int i = 0; i < digits; i++) {
      mod *= 10;
    }
    return (binary % mod).toString().padLeft(digits, '0');
  }

  static Uint8List _hmacSha1(Uint8List key, Uint8List message) {
    const blockSize = 64;
    final k = key.length > blockSize ? _sha1(key) : key;
    final kPad = Uint8List(blockSize);
    kPad.setRange(0, k.length, k);

    final oKeyPad = Uint8List(blockSize + 20);
    final iKeyPad = Uint8List(blockSize + message.length);
    for (int i = 0; i < blockSize; i++) {
      oKeyPad[i] = kPad[i] ^ 0x5c;
      iKeyPad[i] = kPad[i] ^ 0x36;
    }
    iKeyPad.setRange(blockSize, iKeyPad.length, message);
    final inner = _sha1(iKeyPad);
    oKeyPad.setRange(blockSize, oKeyPad.length, inner);
    return _sha1(oKeyPad);
  }

  static Uint8List _sha1(Uint8List data) {
    int h0 = 0x67452301;
    int h1 = 0xEFCDAB89;
    int h2 = 0x98BADCFE;
    int h3 = 0x10325476;
    int h4 = 0xC3D2E1F0;

    final ml = data.length * 8;
    final padLen = ((56 - (data.length + 1) % 64) + 64) % 64;
    final padded = Uint8List(data.length + 1 + padLen + 8);
    padded.setRange(0, data.length, data);
    padded[data.length] = 0x80;
    final bd = ByteData.sublistView(padded);
    bd.setUint32(
      padded.length - 8,
      (ml ~/ 0x100000000) & 0xffffffff,
      Endian.big,
    );
    bd.setUint32(padded.length - 4, ml & 0xffffffff, Endian.big);

    final w = Uint32List(80);
    for (int chunk = 0; chunk < padded.length; chunk += 64) {
      for (int i = 0; i < 16; i++) {
        w[i] = bd.getUint32(chunk + i * 4, Endian.big);
      }
      for (int i = 16; i < 80; i++) {
        final v = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
        w[i] = ((v << 1) | (v >>> 31)) & 0xffffffff;
      }

      int a = h0, b = h1, c = h2, d = h3, e = h4;
      for (int i = 0; i < 80; i++) {
        int f, k;
        if (i < 20) {
          f = (b & c) | ((~b & 0xffffffff) & d);
          k = 0x5A827999;
        } else if (i < 40) {
          f = b ^ c ^ d;
          k = 0x6ED9EBA1;
        } else if (i < 60) {
          f = (b & c) | (b & d) | (c & d);
          k = 0x8F1BBCDC;
        } else {
          f = b ^ c ^ d;
          k = 0xCA62C1D6;
        }
        final temp =
            ((((a << 5) | (a >>> 27)) & 0xffffffff) + f + e + k + w[i]) &
            0xffffffff;
        e = d;
        d = c;
        c = ((b << 30) | (b >>> 2)) & 0xffffffff;
        b = a;
        a = temp;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
    }

    final out = Uint8List(20);
    final obd = ByteData.sublistView(out);
    obd.setUint32(0, h0, Endian.big);
    obd.setUint32(4, h1, Endian.big);
    obd.setUint32(8, h2, Endian.big);
    obd.setUint32(12, h3, Endian.big);
    obd.setUint32(16, h4, Endian.big);
    return out;
  }
}
