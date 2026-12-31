import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../components/st_card.dart';
import '../design/soundtitle_tokens.dart';
import 'passphrase_crypto.dart';
import 'voice_lock_controller.dart';

/// Gate "声音锁" section: spoken passphrase set / change / disable, fuzzy
/// threshold, idle re-lock timeout and the voiceprint toggle.
///
/// Lives on the Gate page (Gate owns the lock). It deliberately has no Port
/// login: the Port session login lives on the Port page. The lock only depends
/// on the stored Port session as a service (STT on Windows, voiceprint).
class GateVoiceLockSettingsCard extends StatefulWidget {
  const GateVoiceLockSettingsCard({super.key, this.controller});

  final GateVoiceLockController? controller;

  @override
  State<GateVoiceLockSettingsCard> createState() =>
      _GateVoiceLockSettingsCardState();
}

class _GateVoiceLockSettingsCardState extends State<GateVoiceLockSettingsCard> {
  late final GateVoiceLockController _c =
      widget.controller ?? GateVoiceLockController.instance;
  String? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_refresh);
    if (!_c.isLoaded) _c.load();
  }

  @override
  void dispose() {
    _c.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  /// Captures the current phrase by voice. Returns the transcript or null.
  Future<String?> _hearCurrentPhrase(String purpose) async {
    setState(() {
      _busy = true;
      _status = '请读出当前口令以$purpose…';
    });
    final attempt = await _c.speech.capture();
    if (!mounted) return null;
    setState(() => _busy = false);
    if (!attempt.sttAvailable) {
      setState(
        () => _status = attempt.message.isEmpty
            ? '此平台无法识别语音，无法$purpose'
            : attempt.message,
      );
      return null;
    }
    final text = attempt.transcript?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _status = '没有听清，请重试');
      return null;
    }
    return text;
  }

  Future<void> _setOrChange() async {
    String? current;
    if (_c.record.hasPassphrase) {
      current = await _hearCurrentPhrase('修改口令');
      if (current == null) return;
      if (!_c.matchHeard(current).matched) {
        setState(() => _status = '当前口令不正确');
        return;
      }
    }
    if (!mounted) return;
    final entered = await _askNewPhrase();
    if (entered == null) return;
    final error = await _c.setPassphrase(entered, currentPhrase: current);
    if (!mounted) return;
    setState(() => _status = error ?? '口令已保存，声音锁已开启');
  }

  Future<String?> _askNewPhrase() async {
    final controller = TextEditingController();
    String? heard;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('设置口令（一句话，不是数字）'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('输入或读出一句口令，例如“芝麻开门今天天气好”。只保存加盐哈希，不保存原文。'),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('voice-lock-new-phrase'),
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(hintText: '口令短语'),
              ),
              if (heard != null) Text('听到：$heard'),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('voice-lock-speak-phrase'),
              onPressed: () async {
                final attempt = await _c.speech.capture();
                heard = attempt.transcript;
                if (heard != null && heard!.trim().isNotEmpty) {
                  controller.text = heard!.trim();
                }
                setDialog(() {});
              },
              child: const Text('用说话输入'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('voice-lock-save-phrase'),
              onPressed: () => Navigator.of(ctx).pop(controller.text),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null) return null;
    final problem = passphraseProblem(result);
    if (problem != null) {
      setState(() => _status = problem);
      return null;
    }
    return result;
  }

  Future<void> _disable() async {
    final current = await _hearCurrentPhrase('关闭声音锁');
    if (current == null) return;
    final error = await _c.disable(current);
    if (!mounted) return;
    setState(() => _status = error ?? '声音锁已关闭');
  }

  @override
  Widget build(BuildContext context) {
    final record = _c.record;
    final has = record.hasPassphrase;
    final isIos = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final isWindows =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    return StCard(
      key: const ValueKey('gate-voice-lock-settings'),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: StColors.accentTint,
                    borderRadius: BorderRadius.circular(StRadius.icon),
                  ),
                  child: const Icon(
                    Icons.lock_outline_rounded,
                    size: 18,
                    color: StColors.accentText,
                  ),
                ),
                const SizedBox(width: 12),
                const Text('Gate 声音锁', style: StType.rowTitle),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _c.isEnabled
                  ? '已开启：打开 Gate 时需要读出口令才能进入。'
                  : (has ? '已关闭。' : '未设置。设置一句口令后，打开 Gate 需要读出它。'),
              key: const ValueKey('voice-lock-state'),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton(
                  key: const ValueKey('voice-lock-set'),
                  onPressed: _busy ? null : _setOrChange,
                  child: Text(has ? '修改口令' : '设置口令'),
                ),
                if (_c.isEnabled)
                  OutlinedButton(
                    key: const ValueKey('voice-lock-disable'),
                    onPressed: _busy ? null : _disable,
                    child: const Text('读口令后关闭'),
                  ),
              ],
            ),
            if (has) ...[
              const SizedBox(height: 8),
              Text('模糊匹配阈值：${record.fuzzyThreshold.toStringAsFixed(2)}'),
              Slider(
                key: const ValueKey('voice-lock-threshold'),
                min: 0.6,
                max: 1.0,
                divisions: 8,
                value: record.fuzzyThreshold.clamp(0.6, 1.0),
                onChanged: (v) => _c.updateOptions(fuzzyThreshold: v),
              ),
              Text(
                '闲置重新上锁：${record.idleTimeoutSeconds == 0 ? '关闭' : '${record.idleTimeoutSeconds} 秒'}',
              ),
              Slider(
                key: const ValueKey('voice-lock-idle'),
                min: 0,
                max: 600,
                divisions: 20,
                value: record.idleTimeoutSeconds.clamp(0, 600).toDouble(),
                onChanged: (v) =>
                    _c.updateOptions(idleTimeoutSeconds: v.round()),
              ),
              SwitchListTile(
                key: const ValueKey('voice-lock-voiceprint'),
                contentPadding: EdgeInsets.zero,
                title: const Text('开锁时同时核对声纹'),
                subtitle: const Text('声纹不可用时会明确提示，只按口令文字开锁。'),
                value: record.requireVoiceprint,
                onChanged: (v) => _c.updateOptions(requireVoiceprint: v),
              ),
            ],
            const SizedBox(height: 4),
            Text(
              '存储：${_c.store.description}。只保存加盐哈希，不保存口令原文。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (isIos)
              Text(
                'iOS 不允许应用阻止切换到其他应用；如需锁定屏幕，请在系统设置中开启“引导式访问”。',
                key: const ValueKey('voice-lock-ios-note'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (isWindows)
              Text(
                'Windows 锁定时可由桌面外壳切换为全屏置顶；无法阻止 Ctrl+Alt+Del。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (_status != null) ...[
              const SizedBox(height: 4),
              Text(_status!, key: const ValueKey('voice-lock-status')),
            ],
          ],
        ),
      ),
    );
  }
}
