import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../gate_lock/gate_voice_lock_settings.dart';
import '../overlay/overlay_panel.dart';
import '../port/mic_occupancy.dart';
import '../port/port_native_channels.dart';
import '../services/gate_hub_client.dart';
import 'gate_hub_panel.dart';

/// Gate tab: Gate owns the lock, the mic and MCP.
///
/// Top to bottom: 声音锁 section, mic strip, connected services (Gate Hub),
/// service search, custom MCP connection, then operation authorisation with
/// the read-only readiness link. The Rust MCP agent registry is not listed
/// here; it is shown on the readiness page so there is only one services list.
class GateTab extends StatelessWidget {
  const GateTab({
    super.key,
    required this.authorizationText,
    required this.readinessLoaded,
    this.lockSectionKey,
    this.hub,
    this.micProvider,
    this.pollInterval = const Duration(seconds: 4),
    this.openUrl,
    this.listen,
    this.overlayPanel,
  });

  /// Key on the 声音锁 section so Setting can scroll to it.
  final Key? lockSectionKey;

  final String authorizationText;
  final bool readinessLoaded;

  final GateHubClient? hub;
  final MicOccupancyProvider? micProvider;
  final Duration pollInterval;
  final bool Function(String url)? openUrl;
  final Future<String?> Function()? listen;

  /// Overlay network card shown in the Gate bridge area (tests inject a
  /// configured fake; production builds the default panel).
  final Widget? overlayPanel;

  @override
  Widget build(BuildContext context) {
    return ListView(
      key: const ValueKey('gate-tab'),
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        GateHubPanel(
          embedded: true,
          hub: hub,
          micProvider: micProvider,
          pollInterval: pollInterval,
          openUrl: openUrl,
          listen: listen,
          leading: [
            const Text('Gate', style: StType.display),
            const SizedBox(height: StSpace.sm),
            const Text('声音锁 · 麦克风 · MCP 服务连接 / 授权', style: StType.caption),
            const SizedBox(height: StSpace.md),
            KeyedSubtree(
              key: lockSectionKey,
              child: const GateVoiceLockSettingsCard(),
            ),
          ],
          trailing: [
            const SizedBox(height: StSpace.lg),
            overlayPanel ??
                OverlayPanel(
                  // On iOS, ssh:// links go through the existing deep-link
                  // channel; platforms without that channel report false and
                  // the panel shows the SSH address instead.
                  onOpenUrl: PortNativeChannels.openReturnUrl,
                ),
            const SizedBox(height: StSpace.lg),
            Card(
              key: const ValueKey('gate-authorization'),
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('操作授权', style: StType.title),
                    const SizedBox(height: StSpace.sm),
                    Text(authorizationText, style: StType.body),
                    const SizedBox(height: StSpace.sm),
                    Text(
                      readinessLoaded ? 'readiness 已读取' : 'readiness 未接入',
                      style: StType.caption,
                    ),
                    const SizedBox(height: StSpace.sm),
                    OutlinedButton(
                      onPressed: () =>
                          Navigator.of(context).pushNamed('/gate-readiness'),
                      child: const Text('查看只读 readiness'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
