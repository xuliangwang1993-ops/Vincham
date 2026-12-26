import 'dart:convert';

import 'local_fs.dart';

/// A browser or agent registered in Port as an allowed source of 2FA events.
enum PortAgentKind { browser, agent }

class RegisteredPortAgent {
  const RegisteredPortAgent({
    required this.id,
    required this.label,
    required this.kind,
    required this.registeredAtMs,
  });

  final String id;
  final String label;
  final PortAgentKind kind;
  final int registeredAtMs;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'kind': kind.name,
    'registered_at_ms': registeredAtMs,
  };

  static RegisteredPortAgent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final label = raw['label'];
    final kind = raw['kind'];
    final registeredAt = raw['registered_at_ms'];
    if (id is! String || id.trim().isEmpty) return null;
    if (label is! String || label.trim().isEmpty) return null;
    if (kind is! String) return null;
    if (registeredAt is! num || !registeredAt.isFinite || registeredAt < 0) {
      return null;
    }
    final parsedKind = PortAgentKind.values.where((v) => v.name == kind);
    if (parsedKind.isEmpty) return null;
    return RegisteredPortAgent(
      id: id.trim(),
      label: label.trim(),
      kind: parsedKind.first,
      registeredAtMs: registeredAt.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RegisteredPortAgent &&
      other.id == id &&
      other.label == label &&
      other.kind == kind &&
      other.registeredAtMs == registeredAtMs;

  @override
  int get hashCode => Object.hash(id, label, kind, registeredAtMs);
}

/// JSON persistence for registered Port browsers/agents.
abstract final class PortAgentRegistryStore {
  static Future<List<RegisteredPortAgent>> load(String path) async {
    try {
      if (!await LocalFs.exists(path)) return const <RegisteredPortAgent>[];
      final decoded = jsonDecode(await LocalFs.readAsString(path));
      if (decoded is! List) return const <RegisteredPortAgent>[];
      final out = <RegisteredPortAgent>[];
      for (final item in decoded) {
        final record = RegisteredPortAgent.fromJson(item);
        if (record != null) out.add(record);
      }
      return out;
    } on Object {
      return const <RegisteredPortAgent>[];
    }
  }

  static Future<void> save(
    String path,
    List<RegisteredPortAgent> records,
  ) async {
    await LocalFs.writeAsStringAtomic(
      path,
      jsonEncode(records.map((r) => r.toJson()).toList()),
    );
  }
}
