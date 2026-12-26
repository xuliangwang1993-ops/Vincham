import 'dart:convert';

import '../platform/local_fs.dart';

/// Local SoundTitle account identity (subject from account.soundtitle.org).
///
/// Stored next to the Core database so the same installation keeps its
/// account binding across launches. When no account is signed in this
/// returns null and the caller falls back to the random installation id.
class AccountIdentity {
  const AccountIdentity({required this.subject, this.email});

  final String subject;
  final String? email;

  Map<String, Object?> toJson() => {'subject': subject, 'email': email};

  static AccountIdentity? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final subject = raw['subject'];
    if (subject is! String || subject.trim().isEmpty) return null;
    final email = raw['email'];
    return AccountIdentity(
      subject: subject.trim(),
      email: email is String && email.trim().isNotEmpty ? email.trim() : null,
    );
  }
}

abstract final class AccountIdentityStore {
  static const String fileName = 'account-identity.json';

  static String _file(String storagePath) =>
      '$storagePath/soundtitle/$fileName';

  static Future<AccountIdentity?> read(String storagePath) async {
    final file = _file(storagePath);
    if (!await LocalFs.exists(file)) return null;
    try {
      return AccountIdentity.fromJson(
        jsonDecode(await LocalFs.readAsString(file)),
      );
    } on Object {
      return null;
    }
  }

  static Future<void> write(
    String storagePath,
    AccountIdentity identity,
  ) async {
    final file = _file(storagePath);
    await LocalFs.writeAsStringAtomic(file, jsonEncode(identity.toJson()));
  }

  static Future<void> clear(String storagePath) async {
    final file = _file(storagePath);
    if (await LocalFs.exists(file)) await LocalFs.delete(file);
  }
}
