/// Non-IO (web) stub: no OS-level microphone detection is possible.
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

class WindowsMicRegistry {
  Future<List<WindowsMicUsage>> read() async => const [];
}
