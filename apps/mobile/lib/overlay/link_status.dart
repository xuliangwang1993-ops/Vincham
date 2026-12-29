import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import 'overlay_channel.dart';
import 'overlay_channel_client.dart';
import 'overlay_profile_store.dart';

/// Read-only link status for the self-developed transport service.
///
/// Reads the stored profile reference and `overlayProfiles` from the native
/// channel. Never reports connected unless native says connected; a missing
/// channel or profile is shown with its concrete reason.
class LinkStatusCard extends StatefulWidget {
  const LinkStatusCard({
    super.key,
    this.channel,
    this.profileStore,
    this.pollInterval = const Duration(seconds: 6),
  });

  final OverlayChannel? channel;
  final OverlayProfileStore? profileStore;
  final Duration pollInterval;

  @override
  State<LinkStatusCard> createState() => _LinkStatusCardState();
}

class _LinkStatusCardState extends State<LinkStatusCard> {
  late final OverlayChannel _channel =
      widget.channel ?? MethodChannelOverlay();
  late final OverlayProfileStore _store =
      widget.profileStore ?? const FileOverlayProfileStore();

  OverlayChannelResult? _link;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final profile = await _store.read();
    if (!mounted) return;
    if (profile == null) {
      setState(() {
        _link = null;
        _loading = false;
        _error = '未配置传输服务 profile（${_store.description}）';
      });
      return;
    }
    final result = await _channel.overlayProfiles(profile.profileId);
    if (!mounted) return;
    setState(() {
      _link = result;
      _loading = false;
      if (!result.channelAvailable) {
        _error = '传输服务通道不可用：${result.message}';
      } else if (result.state == OverlayConnectionState.error) {
        _error = result.message.isEmpty
            ? '传输服务状态读取失败（${result.code}）'
            : result.message;
      } else {
        _error = null;
      }
    });
  }

  String get _text {
    if (_loading) return '查询中…';
    if (_error != null) return _error!;
    final l = _link;
    if (l == null) return '未配置';
    if (l.state == OverlayConnectionState.error && l.message.isNotEmpty) {
      return '${l.state.label}：${l.message}';
    }
    return l.state.label;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connected = _error == null && (_link?.isConnected ?? false);
    return Card(
      key: const ValueKey('link-status-card'),
      child: Padding(
        padding: const EdgeInsets.all(StSpace.md),
        child: Row(
          children: [
            Icon(
              connected ? Icons.link_rounded : Icons.link_off_rounded,
              size: 18,
              color: connected ? StColors.greenKey : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: StSpace.xs),
            const Text('链路状态', style: StType.label),
            const SizedBox(width: StSpace.sm),
            Expanded(
              child: Text(
                _text,
                key: const ValueKey('link-status-text'),
                textAlign: TextAlign.end,
                style: StType.body.copyWith(
                  color: _error != null ? scheme.error : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
