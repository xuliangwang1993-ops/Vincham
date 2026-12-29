/// Voice intents for the Vincham overlay network.
///
/// Only a small fixed vocabulary is recognised: connect, disconnect,
/// SSH to an authorized device, and revoke an existing authorization. Anything
/// else — including shell-like text — is rejected as unsupported. The parser
/// never builds a shell command; SSH only produces an address to open.
library;

enum OverlayVoiceAction {
  connect,
  disconnect,
  ssh,
  revokeAuthorization,
  unsupported,
}

class OverlayVoiceIntent {
  const OverlayVoiceIntent({
    required this.action,
    this.deviceQuery = '',
    this.reason = '',
    this.raw = '',
  });

  final OverlayVoiceAction action;
  final String deviceQuery;
  final String reason;
  final String raw;

  bool get isSupported => action != OverlayVoiceAction.unsupported;
}

/// Characters that suggest a shell command line rather than a spoken intent.
final RegExp _shellLike = RegExp(
  r'[;|&$`<>()\\]|\b(sudo|rm|sh|bash|curl|wget)\b',
  caseSensitive: false,
);

const List<String> _networkWords = [
  'overlay',
  'overlay网络',
  'overlay 网络',
  '虚拟网络',
  '虚拟专用网',
  '设备网络',
  'gate网络',
  'gate 网络',
  'vincham网络',
  'vincham 网络',
  'vincham',
  'vpn',
  '网络',
];

String _normalize(String text) => text
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[，。！？,.!?]+$'), '')
    .replaceAll(RegExp(r'\s+'), ' ');

String _stripNetworkLabel(String target) {
  var t = target.trim();
  // Drop leading prepositions left over from "ssh 到 X".
  t = t.replaceFirst(RegExp(r'^(到|去|连接|连|至)\s*'), '');
  return t.trim();
}

/// Parses one transcript into a supported intent or an explicit refusal.
OverlayVoiceIntent parseOverlayVoiceIntent(String transcript) {
  final raw = transcript.trim();
  final text = _normalize(raw);
  if (text.isEmpty) {
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.unsupported,
      reason: '没有听清指令',
      raw: raw,
    );
  }
  if (_shellLike.hasMatch(text)) {
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.unsupported,
      reason: '只支持设备网络语音意图，不接受任意命令',
      raw: raw,
    );
  }

  // 1. SSH to an authorized device: "ssh 到 服务器", "ssh 服务器", "通过ssh连接服务器".
  final ssh = RegExp(r'^(?:通过\s*)?ssh\s*(?:到|连接|连|去|登录)?\s*(.*)$')
      .firstMatch(text);
  if (ssh != null) {
    final target = _stripNetworkLabel(ssh.group(1) ?? '');
    if (target.isEmpty) {
      return OverlayVoiceIntent(
        action: OverlayVoiceAction.unsupported,
        reason: '请说出要 SSH 的已授权设备名称',
        raw: raw,
      );
    }
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.ssh,
      deviceQuery: target,
      raw: raw,
    );
  }
  final sshTo = RegExp(r'^(?:打开|跳转|进入)\s*ssh\s*(?:到)?\s*(.+)$')
      .firstMatch(text);
  if (sshTo != null) {
    final target = _stripNetworkLabel(sshTo.group(1) ?? '');
    if (target.isEmpty) {
      return OverlayVoiceIntent(
        action: OverlayVoiceAction.unsupported,
        reason: '请说出要 SSH 的已授权设备名称',
        raw: raw,
      );
    }
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.ssh,
      deviceQuery: target,
      raw: raw,
    );
  }

  // 2. Revoke an existing authorization (authorization change).
  final revoke = RegExp(r'^(?:撤销|取消|收回|移除)\s*(?:对)?\s*(.+?)\s*(?:的)?\s*授权$')
      .firstMatch(text);
  if (revoke != null) {
    final target = _stripNetworkLabel(revoke.group(1) ?? '');
    if (target.isEmpty) {
      return OverlayVoiceIntent(
        action: OverlayVoiceAction.unsupported,
        reason: '请说出要撤销授权的设备名称',
        raw: raw,
      );
    }
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.revokeAuthorization,
      deviceQuery: target,
      raw: raw,
    );
  }
  // Granting a new authorization needs source/target/service choices; voice
  // only revokes, so say so explicitly instead of guessing.
  if (RegExp(r'^(授权|允许|添加授权|新增授权)').hasMatch(text)) {
    return OverlayVoiceIntent(
      action: OverlayVoiceAction.unsupported,
      reason: '新增授权暂不支持语音，请在设备列表中手动确认',
      raw: raw,
    );
  }

  // 3. Connect / disconnect the overlay network.
  bool mentionsNetwork(String rest) {
    final r = rest.trim();
    if (r.isEmpty) return false;
    for (final word in _networkWords) {
      if (r == word || r.endsWith(' $word') || r.startsWith('$word ')) {
        return true;
      }
    }
    return r == 'network' || r == 'vincham overlay';
  }

  final connect = RegExp(r'^(?:连接|连上|接入|打开|开启|启动)\s*(.+)$').firstMatch(text);
  if (connect != null && mentionsNetwork(connect.group(1) ?? '')) {
    return OverlayVoiceIntent(action: OverlayVoiceAction.connect, raw: raw);
  }
  final disconnect = RegExp(r'^(?:断开|断掉|关闭|关掉|退出|停止)\s*(.*)$').firstMatch(text);
  if (disconnect != null) {
    final rest = (disconnect.group(1) ?? '').trim();
    if (rest.isEmpty ||
        mentionsNetwork(rest) ||
        rest == '连接' ||
        rest == 'overlay 连接') {
      return OverlayVoiceIntent(
        action: OverlayVoiceAction.disconnect,
        raw: raw,
      );
    }
  }
  if (text == '连接overlay' || text == '断开overlay') {
    return OverlayVoiceIntent(
      action: text.startsWith('连接')
          ? OverlayVoiceAction.connect
          : OverlayVoiceAction.disconnect,
      raw: raw,
    );
  }

  return OverlayVoiceIntent(
    action: OverlayVoiceAction.unsupported,
    reason: '未支持该指令。可以说：连接设备网络 / 断开设备网络 / SSH 到 <已授权设备>',
    raw: raw,
  );
}
