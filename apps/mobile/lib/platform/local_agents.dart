import 'package:flutter/services.dart';

import '../bridge/generated/mcp_hub.dart';
import '../bridge/st_bridge.dart';

/// An agent app installed on this device (detected via PackageManager).
class LocalAgent {
  const LocalAgent({required this.packageName, required this.label});

  final String packageName;
  final String label;

  /// Stable hub id for a local agent.
  String get agentId => 'local:$packageName';
}

/// Heuristic: does an installed app look like an AI agent?
bool looksLikeAgent(String packageName, String label) {
  final hay = '${packageName.toLowerCase()} ${label.toLowerCase()}';
  const keys = <String>[
    'agent',
    'gpt',
    'chatgpt',
    'openai',
    'claude',
    'anthropic',
    'gemini',
    'bard',
    'copilot',
    'perplexity',
    'cursor',
    'continue',
    'grok',
    'xai',
    'deepseek',
    'qwen',
    'kimi',
    'doubao',
    'manus',
  ];
  for (final k in keys) {
    if (hay.contains(k)) return true;
  }
  return false;
}

class LocalAgents {
  static const MethodChannel _channel = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );

  /// Scans installed launchable apps and keeps only likely agents.
  static Future<List<LocalAgent>> scan() async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('scanLocalAgents');
      final out = <LocalAgent>[];
      for (final item in raw ?? const <dynamic>[]) {
        if (item is Map) {
          final pkg = '${item['packageName'] ?? ''}';
          final label = '${item['label'] ?? pkg}';
          if (pkg.isEmpty) continue;
          if (!looksLikeAgent(pkg, label)) continue;
          out.add(LocalAgent(packageName: pkg, label: label));
        }
      }
      return out;
    } on MissingPluginException {
      return const <LocalAgent>[];
    }
  }

  /// Deprecated: Gate's single authoritative service registry is now Python
  /// hub.py on the server. Kept only for legacy compatibility.
  @Deprecated('Gate registry is unified in Python hub.py')
  static Future<List<LocalAgent>> autoRegister() async {
    final found = await scan();
    if (found.isEmpty) return found;
    final existing = await StBridge.mcpListAgents();
    final have = existing.map((e) => e.agentId).toSet();
    final registered = <LocalAgent>[];
    for (final a in found) {
      if (have.contains(a.agentId)) {
        registered.add(a);
        continue;
      }
      await StBridge.mcpRegisterAgent(
        McpAgentRegistration(
          agentId: a.agentId,
          displayName: a.label,
          transport: 'mcp',
          online: true,
          micHandoff: true,
          voiceControl: const <String>[
            'raise_to_front',
            'handoff_to_background',
          ],
        ),
      );
      registered.add(a);
    }
    return registered;
  }
}
