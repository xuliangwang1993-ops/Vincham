import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../services/gate_hub_client.dart';
import 'windows_mic_registry_stub.dart'
    if (dart.library.io) 'windows_mic_registry_io.dart';

/// One entry in the top mic-occupancy strip.
class MicOccupant {
  const MicOccupant({
    required this.id,
    required this.name,
    required this.kind,
    required this.isHolder,
    this.usingMicNow = false,
    this.systemDetected = false,
    this.url = '',
    this.lastHeartbeat = '',
  });

  final String id;
  final String name;
  final String kind;

  /// Current holder according to the Gate Hub arbitration registry.
  final bool isHolder;

  /// Windows only: the OS reports this app is capturing the mic right now.
  final bool usingMicNow;

  /// True when this entry came from OS-level detection rather than the registry.
  final bool systemDetected;
  final String url;
  final String lastHeartbeat;

  MicOccupant copyWith({bool? isHolder, bool? usingMicNow, String? url}) =>
      MicOccupant(
        id: id,
        name: name,
        kind: kind,
        isHolder: isHolder ?? this.isHolder,
        usingMicNow: usingMicNow ?? this.usingMicNow,
        systemDetected: systemDetected,
        url: url ?? this.url,
        lastHeartbeat: lastHeartbeat,
      );
}

class MicOccupancySnapshot {
  const MicOccupancySnapshot({
    required this.occupants,
    required this.holderId,
    required this.holderName,
    required this.sourceLabel,
  });

  final List<MicOccupant> occupants;
  final String holderId;
  final String holderName;
  final String sourceLabel;
}

class MicActionOutcome {
  const MicActionOutcome({
    required this.ok,
    required this.message,
    this.url = '',
  });
  final bool ok;
  final String message;
  final String url;
}

/// Abstraction over "which apps can/do use the mic".
///
/// * [HubMicOccupancyProvider] — cooperative registry (Gate Hub). Used on web,
///   iOS and Android, where the OS does not let an app enumerate other apps'
///   microphone use.
/// * [WindowsMicOccupancyProvider] — adds real OS detection from the Windows
///   CapabilityAccessManager ConsentStore, merged with the hub registry.
abstract class MicOccupancyProvider {
  String get sourceLabel;

  /// Honest, user-facing note about what this platform can and cannot see.
  String get limitationNote;

  /// Whether OS-level detection of other apps' mic use is available.
  bool get supportsSystemDetection;

  Future<MicOccupancySnapshot> snapshot();

  /// Cooperative hand-over: updates the arbitration registry only.
  Future<MicActionOutcome> handMicTo(String appId);

  /// Give the mic back to Vin-Cham.
  Future<MicActionOutcome> reclaimMic();

  /// Resolve a spoken/typed command such as "把麦给 X".
  Future<MicActionOutcome> voiceCommand(String text);
}

const String kHubLimitationNote =
    '来源：Gate Hub 麦克风仲裁登记表。网页和 iOS 无法查看其他应用是否真的在用麦克风，'
    '这里只显示已登记、已连接且支持麦克风的应用；断开或注销的应用会自动消失。'
    '“交麦”只更新登记表里的持有者，不会强制切换其他应用的录音。';

const String kWindowsLimitationNote =
    '来源：Windows 麦克风权限记录（CapabilityAccessManager）+ Gate Hub 登记表。'
    '系统记录能看出哪个桌面应用正在或最近用过麦克风，但“交麦”同样只更新登记表，'
    'Windows 不允许一个应用强制接管另一个应用的录音。';

class HubMicOccupancyProvider implements MicOccupancyProvider {
  HubMicOccupancyProvider(this.hub);

  final GateHubClient hub;

  @override
  String get sourceLabel => 'Gate Hub 登记表';

  @override
  String get limitationNote => kHubLimitationNote;

  @override
  bool get supportsSystemDetection => false;

  @override
  Future<MicOccupancySnapshot> snapshot() async {
    final results = await Future.wait([hub.fetchMic(), hub.fetchApps()]);
    final mic = results[0] as MicState;
    final apps = results[1] as List<HubApp>;
    final byId = {for (final a in apps) a.id: a};
    final occupants = <MicOccupant>[];
    final seen = <String>{};
    for (final c in mic.candidates) {
      // Hub already filters mic_capable && connected; re-check defensively so
      // closed/disconnected apps never linger in the strip.
      if (c.status.isNotEmpty && c.status != 'connected') continue;
      final app = byId[c.id];
      if (app != null && !app.online) continue;
      seen.add(c.id);
      occupants.add(
        MicOccupant(
          id: c.id,
          name: c.name.isEmpty ? c.id : c.name,
          kind: c.kind,
          isHolder: c.id == mic.holderId,
          url: app?.url ?? '',
          lastHeartbeat: c.lastHeartbeat,
        ),
      );
    }
    // Holder that is Vin-Cham itself is shown as a chip too, so the user can
    // see who holds the mic when no background app does.
    if (mic.holderId.isNotEmpty && !seen.contains(mic.holderId)) {
      occupants.insert(
        0,
        MicOccupant(
          id: mic.holderId,
          name: mic.holderName.isEmpty ? mic.holderId : mic.holderName,
          kind: 'self',
          isHolder: true,
        ),
      );
    }
    return MicOccupancySnapshot(
      occupants: occupants,
      holderId: mic.holderId,
      holderName: mic.holderName,
      sourceLabel: sourceLabel,
    );
  }

  @override
  Future<MicActionOutcome> handMicTo(String appId) async {
    if (appId == 'vincham') return reclaimMic();
    final r = await hub.assignMic(appId);
    return MicActionOutcome(ok: r.ok, message: r.message);
  }

  @override
  Future<MicActionOutcome> reclaimMic() async {
    final r = await hub.reclaimMic();
    return MicActionOutcome(ok: r.ok, message: r.message);
  }

  @override
  Future<MicActionOutcome> voiceCommand(String text) async {
    final r = await hub.resolveVoice(text);
    return MicActionOutcome(ok: r.ok, message: r.message, url: r.url);
  }
}

/// Windows: merges OS-detected microphone users with the hub registry.
class WindowsMicOccupancyProvider extends HubMicOccupancyProvider {
  WindowsMicOccupancyProvider(super.hub, {WindowsMicRegistry? registry})
    : registry = registry ?? WindowsMicRegistry();

  final WindowsMicRegistry registry;

  @override
  String get sourceLabel => 'Windows 系统检测 + Gate Hub';

  @override
  String get limitationNote => kWindowsLimitationNote;

  @override
  bool get supportsSystemDetection => true;

  @override
  Future<MicOccupancySnapshot> snapshot() async {
    final base = await super.snapshot();
    List<WindowsMicUsage> usage;
    try {
      usage = await registry.read();
    } on Object {
      return base;
    }
    final occupants = [...base.occupants];
    final matched = <int>{};
    for (var i = 0; i < occupants.length; i++) {
      final o = occupants[i];
      for (var j = 0; j < usage.length; j++) {
        if (_matches(o, usage[j])) {
          matched.add(j);
          occupants[i] = o.copyWith(usingMicNow: usage[j].inUse);
        }
      }
    }
    for (var j = 0; j < usage.length; j++) {
      if (matched.contains(j)) continue;
      final u = usage[j];
      // Only show system apps that are using the mic now or used it recently;
      // stale history entries are treated as closed and hidden.
      if (!u.inUse && !u.recentlyUsed) continue;
      occupants.add(
        MicOccupant(
          id: 'win:${u.key}',
          name: u.displayName,
          kind: u.packaged ? 'windows-app' : 'desktop',
          isHolder: false,
          usingMicNow: u.inUse,
          systemDetected: true,
          url: u.packaged ? 'ms-settings:privacy-microphone' : '',
        ),
      );
    }
    return MicOccupancySnapshot(
      occupants: occupants,
      holderId: base.holderId,
      holderName: base.holderName,
      sourceLabel: sourceLabel,
    );
  }

  static bool _matches(MicOccupant o, WindowsMicUsage u) {
    String norm(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');
    final a = norm(o.name);
    final b = norm(u.displayName);
    final id = norm(o.id);
    if (b.isEmpty) return false;
    return (a.isNotEmpty && (a.contains(b) || b.contains(a))) ||
        (id.isNotEmpty && b.contains(id));
  }

  @override
  Future<MicActionOutcome> handMicTo(String appId) async {
    if (appId.startsWith('win:')) {
      return const MicActionOutcome(
        ok: false,
        message: '该应用只在 Windows 系统记录里出现，未在 Gate Hub 登记，无法通过登记表交麦',
      );
    }
    return super.handMicTo(appId);
  }
}

/// Picks the provider for the current platform.
MicOccupancyProvider createMicOccupancyProvider(GateHubClient hub) {
  if (!kIsWeb && Platform.isWindows) {
    return WindowsMicOccupancyProvider(hub);
  }
  return HubMicOccupancyProvider(hub);
}
