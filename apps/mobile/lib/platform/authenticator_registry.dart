import 'dart:convert';

import 'local_fs.dart';

/// Which kind of authenticator is allowed to hand verification codes to Port.
enum AuthenticatorKind { sms, email, totp, other }

/// A Port-side authorization record for an authenticator that may provide
/// verification codes. Reading still requires authorization on the
/// authenticator itself; this record only says Port has accepted that
/// authenticator.
class AuthorizedAuthenticator {
  const AuthorizedAuthenticator({
    required this.id,
    required this.label,
    required this.kind,
    required this.authorizedAtMs,
  });

  final String id;
  final String label;
  final AuthenticatorKind kind;
  final int authorizedAtMs;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'kind': kind.name,
    'authorized_at_ms': authorizedAtMs,
  };

  static AuthorizedAuthenticator? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final label = raw['label'];
    final kind = raw['kind'];
    final authorizedAt = raw['authorized_at_ms'];
    if (id is! String || id.trim().isEmpty) return null;
    if (label is! String || label.trim().isEmpty) return null;
    if (kind is! String) return null;
    if (authorizedAt is! num || !authorizedAt.isFinite || authorizedAt < 0) {
      return null;
    }
    final parsedKind = AuthenticatorKind.values.where((v) => v.name == kind);
    if (parsedKind.isEmpty) return null;
    return AuthorizedAuthenticator(
      id: id.trim(),
      label: label.trim(),
      kind: parsedKind.first,
      authorizedAtMs: authorizedAt.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AuthorizedAuthenticator &&
      other.id == id &&
      other.label == label &&
      other.kind == kind &&
      other.authorizedAtMs == authorizedAtMs;

  @override
  int get hashCode => Object.hash(id, label, kind, authorizedAtMs);
}

/// JSON persistence for the authorized-authenticator registry.
/// Missing, unreadable, or malformed files are treated as an empty registry.
abstract final class AuthenticatorRegistryStore {
  static Future<List<AuthorizedAuthenticator>> load(String path) async {
    try {
      if (!await LocalFs.exists(path)) return const <AuthorizedAuthenticator>[];
      final decoded = jsonDecode(await LocalFs.readAsString(path));
      if (decoded is! List) return const <AuthorizedAuthenticator>[];
      final out = <AuthorizedAuthenticator>[];
      for (final item in decoded) {
        final record = AuthorizedAuthenticator.fromJson(item);
        if (record != null) out.add(record);
      }
      return out;
    } on Object {
      return const <AuthorizedAuthenticator>[];
    }
  }

  static Future<void> save(
    String path,
    List<AuthorizedAuthenticator> records,
  ) async {
    await LocalFs.writeAsStringAtomic(
      path,
      jsonEncode(records.map((r) => r.toJson()).toList()),
    );
  }
}
