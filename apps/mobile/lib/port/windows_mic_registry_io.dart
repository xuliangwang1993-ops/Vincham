import 'dart:io';

class WindowsMicUsage {
  const WindowsMicUsage({
    required this.key,
    required this.displayName,
    required this.packaged,
    required this.inUse,
    required this.recentlyUsed,
  });

  final String key;
  final String displayName;
  final bool packaged;
  final bool inUse;
  final bool recentlyUsed;
}

/// Reads which desktop apps use the microphone from
/// HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone
/// (and its NonPackaged subkey). An app is "in use" when LastUsedTimeStart != 0
/// and LastUsedTimeStop == 0.
class WindowsMicRegistry {
  WindowsMicRegistry({this.recentWindow = const Duration(minutes: 10)});

  final Duration recentWindow;

  static const _root =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone';

  Future<List<WindowsMicUsage>> read() async {
    if (!Platform.isWindows) return const [];
    final result = await Process.run('reg', ['query', _root, '/s']);
    if (result.exitCode != 0) return const [];
    return parseRegQueryOutput(
      result.stdout.toString(),
      now: DateTime.now().toUtc(),
      recentWindow: recentWindow,
    );
  }
}

/// Parses "reg query ... /s" output. Public for unit tests.
List<WindowsMicUsage> parseRegQueryOutput(
  String output, {
  required DateTime now,
  Duration recentWindow = const Duration(minutes: 10),
}) {
  final out = <WindowsMicUsage>[];
  String? currentKey;
  int? start;
  int? stop;
  var nonPackaged = false;

  void flush() {
    final key = currentKey;
    if (key == null) return;
    final s = start ?? 0;
    final e = stop ?? 0;
    if (s == 0) return;
    final startedAt = _fileTimeToUtc(s);
    final inUse = e == 0;
    final lastStop = e == 0 ? null : _fileTimeToUtc(e);
    final recently =
        inUse ||
        (lastStop != null && now.difference(lastStop).abs() <= recentWindow);
    out.add(
      WindowsMicUsage(
        key: key,
        displayName: _displayName(key, nonPackaged),
        packaged: !nonPackaged,
        inUse: inUse,
        recentlyUsed: recently && startedAt.year > 1601,
      ),
    );
  }

  for (final rawLine in output.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.toUpperCase().startsWith('HKEY_')) {
      flush();
      currentKey = null;
      start = null;
      stop = null;
      final lower = line.toLowerCase();
      final idx = lower.indexOf(r'\consentstore\microphone\');
      if (idx < 0) continue;
      final sub = line.substring(idx + r'\consentstore\microphone\'.length);
      if (sub.isEmpty) continue;
      nonPackaged = sub.toLowerCase().startsWith('nonpackaged');
      if (nonPackaged) {
        final rest = sub.substring('nonpackaged'.length);
        if (rest.isEmpty || rest == r'\') continue; // the container key itself
        currentKey = rest.startsWith(r'\') ? rest.substring(1) : rest;
      } else {
        currentKey = sub;
      }
      continue;
    }
    final m = RegExp(
      r'^(LastUsedTimeStart|LastUsedTimeStop)\s+REG_QWORD\s+0x([0-9a-fA-F]+)',
    ).firstMatch(line);
    if (m != null && currentKey != null) {
      final v = int.tryParse(m.group(2)!, radix: 16) ?? 0;
      if (m.group(1) == 'LastUsedTimeStart') {
        start = v;
      } else {
        stop = v;
      }
    }
  }
  flush();
  return out;
}

DateTime _fileTimeToUtc(int fileTime) {
  // FILETIME: 100ns intervals since 1601-01-01 UTC.
  final micros = fileTime ~/ 10;
  return DateTime.utc(1601).add(Duration(microseconds: micros));
}

String _displayName(String key, bool nonPackaged) {
  if (nonPackaged) {
    // NonPackaged keys are exe paths with '\' replaced by '#'.
    final path = key.replaceAll('#', r'\');
    final exe = path.split(r'\').last;
    return exe.toLowerCase().endsWith('.exe')
        ? exe.substring(0, exe.length - 4)
        : exe;
  }
  // Packaged: PackageFamilyName like Microsoft.WindowsCamera_8wekyb3d8bbwe
  final name = key.split('_').first;
  final parts = name.split('.');
  return parts.isEmpty ? key : parts.last;
}
