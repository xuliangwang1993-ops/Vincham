import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';
import '../services/field_monitor_service.dart';
import 'st_card.dart';

/// Compact entry tile shown inside Vincham's Setting tab (keeps first-screen layout intact).
class FieldMonitorEntryTile extends StatelessWidget {
  const FieldMonitorEntryTile({super.key, this.service});

  final FieldMonitorService? service;

  @override
  Widget build(BuildContext context) {
    return StCard(
      key: const ValueKey('field-monitor-entry-card'),
      padding: EdgeInsets.zero,
      child: ListTile(
        key: const ValueKey('field-monitor-entry-tile'),
        minLeadingWidth: 34,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: StSpace.cardPad,
          vertical: 2,
        ),
        leading: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: StColors.accentTint,
            borderRadius: BorderRadius.circular(StRadius.icon),
          ),
          child: const Icon(
            Icons.hearing_rounded,
            size: 18,
            color: StColors.accentText,
          ),
        ),
        title: const Text('监听与拾音增强', style: StType.rowTitle),
        subtitle: const Text(
          '无耳机实时监听 · 高增益拾取弱人声 · 本机离线录音',
          style: StType.caption,
        ),
        trailing: const Icon(
          Icons.chevron_right,
          size: 18,
          color: StColors.textTertiary,
        ),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => FieldMonitorPage(service: service),
            ),
          );
        },
      ),
    );
  }
}

/// Full-screen monitor & recorder page reached from Vincham Setting.
class FieldMonitorPage extends StatelessWidget {
  const FieldMonitorPage({super.key, this.service});

  final FieldMonitorService? service;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StColors.background,
      appBar: AppBar(
        title: const Text('监听与拾音增强', style: StType.title),
        backgroundColor: StColors.background,
        foregroundColor: StColors.foreground,
        elevation: 0,
        scrolledUnderElevation: 0,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: StColors.line),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(StSpace.page, 10, StSpace.page, 28),
          child: FieldMonitorCard(service: service),
        ),
      ),
    );
  }
}

/// High-gain headphone-free field monitor panel. Offline on-device DSP only.
class FieldMonitorCard extends StatefulWidget {
  const FieldMonitorCard({
    super.key,
    this.service,
    this.initialMode = FieldMonitorMode.monitor,
  });

  final FieldMonitorService? service;
  final FieldMonitorMode initialMode;

  @override
  State<FieldMonitorCard> createState() => _FieldMonitorCardState();
}

class _FieldMonitorCardState extends State<FieldMonitorCard> {
  late final FieldMonitorService _service = widget.service ?? FieldMonitorService();
  StreamSubscription<FieldMonitorSnapshot>? _sub;

  FieldMonitorMode _mode = FieldMonitorMode.monitor;
  bool _running = false;
  bool _busy = false;
  double _gainDb = 18.0;
  double _noiseGateDb = -62.0;
  double _monitorGain = 1.0;
  double _peakDb = -120.0;
  double _rmsDb = -120.0;
  double _elapsedSeconds = 0.0;
  String? _error;
  String? _lastSavedPath;
  List<Map<String, dynamic>> _recordings = const [];
  String? _playingPath;
  bool _autoEnhance = true;
  bool _enhancing = false;
  double _noiseReductionDb = 18.0;
  double _targetLevelDb = -16.0;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    unawaited(_refreshRecordings());
    _sub = _service.events.listen((snapshot) {
      if (!mounted) return;
      setState(() {
        _applySnapshot(snapshot, keepMode: true);
      });
    }, onError: (_) {
      // Non-iOS hosts or tests without native events still work via explicit calls.
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    unawaited(_service.stopPlayback().catchError((_) {}));
    super.dispose();
  }

  Future<void> _refreshRecordings() async {
    try {
      final list = await _service.listRecordings();
      if (mounted) setState(() => _recordings = list);
    } on Object {
      // Non-iOS host / unimplemented channel: leave list empty.
    }
  }

  Future<void> _togglePlay(String path) async {
    try {
      if (_playingPath == path) {
        await _service.stopPlayback();
        if (mounted) setState(() => _playingPath = null);
      } else {
        await _service.playRecording(path);
        if (mounted) setState(() => _playingPath = path);
      }
    } on Object catch (e) {
      if (mounted) setState(() => _error = '播放失败：$e');
    }
  }

  Future<void> _runEnhance(String sourcePath) async {
    if (_enhancing) return;
    setState(() {
      _enhancing = true;
      _error = null;
    });
    try {
      await _service.enhanceRecording(
        sourcePath,
        noiseReductionDb: _noiseReductionDb,
        targetLevelDb: _targetLevelDb,
      );
      if (!mounted) return;
      setState(() {
        _enhancing = false;
      });
      await _refreshRecordings();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _enhancing = false;
        _error = '降噪提电平失败：$e';
      });
      await _refreshRecordings();
    }
  }

  Future<void> _share(String path) async {
    try {
      await _service.shareRecording(path);
    } on Object catch (e) {
      if (mounted) setState(() => _error = '导出失败：$e');
    }
  }

  void _applySnapshot(FieldMonitorSnapshot s, {bool keepMode = false}) {
    _running = s.running;
    if (!keepMode) _mode = s.mode;
    _peakDb = s.running ? s.peakDb : (s.peakDb > -119 ? s.peakDb : -120.0);
    _rmsDb = s.running ? s.rmsDb : (s.rmsDb > -119 ? s.rmsDb : -120.0);
    _elapsedSeconds = s.elapsedSeconds;
    if (!s.running && s.outputPath.isNotEmpty) {
      _lastSavedPath = s.outputPath;
      if (s.stoppedReason.isNotEmpty && s.stoppedReason != '用户停止') {
        _error = s.stoppedReason;
      }
    }
  }

  Future<void> _toggle() async {
    if (_busy) return;
    if (_running) {
      await _stop();
    } else {
      await _start();
    }
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final snapshot = await _service.start(
        mode: _mode,
        gainDb: _gainDb,
        noiseGateDb: _noiseGateDb,
        monitorGain: _monitorGain,
      );
      if (!mounted) return;
      setState(() {
        _applySnapshot(snapshot);
        if (_running) {
          _lastSavedPath = null;
        }
        _busy = false;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _running = false;
        _error = e.message ?? '启动失败';
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _running = false;
        _error = '启动监听失败：$e';
      });
    }
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      final snapshot = await _service.stop();
      if (!mounted) return;
      setState(() {
        _running = false;
        _peakDb = -120.0;
        _rmsDb = -120.0;
        if (snapshot.outputPath.isNotEmpty) {
          _lastSavedPath = snapshot.outputPath;
        }
        _busy = false;
      });
      final savedPath = _lastSavedPath;
      if (_autoEnhance && savedPath != null && savedPath.isNotEmpty) {
        unawaited(_runEnhance(savedPath));
      } else {
        unawaited(_refreshRecordings());
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _running = false;
        _error = '停止监听失败：$e';
      });
    }
  }

  void _updateParam({double? gain, double? gate, double? volume, FieldMonitorMode? mode}) {
    setState(() {
      if (gain != null) _gainDb = gain;
      if (gate != null) _noiseGateDb = gate;
      if (volume != null) _monitorGain = volume;
      if (mode != null) _mode = mode;
    });
    if (_running && mode == null) {
      unawaited(_service.updateSettings(
        gainDb: gain,
        noiseGateDb: gate,
        monitorGain: volume ?? _monitorGain,
      ).catchError((_) => FieldMonitorSnapshot.initial));
    }
  }

  @override
  Widget build(BuildContext context) {
    return StCard(
      key: const ValueKey('field-monitor-card'),
      padding: const EdgeInsets.all(StSpace.cardPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('实时监听面板', style: StType.title),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: _running
                      ? StColors.ok.withValues(alpha: 0.16)
                      : StColors.chipSurface,
                  borderRadius: BorderRadius.circular(StRadius.pill),
                  border: Border.all(color: StColors.line),
                ),
                child: Text(
                  _busy ? '处理中' : (_running ? '运行中' : '已停止'),
                  key: const ValueKey('field-monitor-status-pill'),
                  style: StType.caption.copyWith(
                    color: _running ? StColors.ok : StColors.mutedForeground,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: StSpace.xs),
          const Text(
            '无需耳机即可高增益拾取微弱人声；本机离线处理，不上传音频。',
            style: StType.caption,
          ),
          const SizedBox(height: StSpace.sm),
          SegmentedButton<FieldMonitorMode>(
            key: const ValueKey('field-monitor-mode-segment'),
            style: SegmentedButton.styleFrom(
              backgroundColor: StColors.backgroundAlt,
              foregroundColor: StColors.mutedForeground,
              selectedBackgroundColor: StColors.accentTint,
              selectedForegroundColor: StColors.accentText,
              side: const BorderSide(color: StColors.line),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(StRadius.md),
              ),
              textStyle: StType.label,
            ),
            segments: [
              for (final m in FieldMonitorMode.values)
                ButtonSegment<FieldMonitorMode>(
                  value: m,
                  icon: Icon(
                    m == FieldMonitorMode.monitor
                        ? Icons.volume_up_rounded
                        : Icons.fiber_manual_record_rounded,
                    size: 18,
                  ),
                  label: Text(m.label),
                ),
            ],
            selected: {_mode},
            onSelectionChanged: _busy
                ? null
                : (selected) {
                    final next = selected.first;
                    _updateParam(mode: next);
                    if (_running) {
                      unawaited(_restartInNewMode(next));
                    }
                  },
          ),
          const SizedBox(height: StSpace.sm),
          Row(
            children: [
              Expanded(
                child: _LevelBar(
                  label: '输入电平',
                  db: _peakDb,
                  color: StColors.mutedForeground,
                ),
              ),
              const SizedBox(width: StSpace.sm),
              Expanded(
                child: _LevelBar(
                  label: '增强输出',
                  db: _rmsDb,
                  color: _rmsDb > -6 ? StColors.warning : StColors.ok,
                ),
              ),
            ],
          ),
          const SizedBox(height: StSpace.sm),
          Row(
            children: [
              Expanded(
                child: Text(
                  '计时 ${formatMonitorDuration(_elapsedSeconds)}',
                  key: const ValueKey('field-monitor-elapsed'),
                  style: StType.caption,
                ),
              ),
              Expanded(
                child: Text(
                  '峰值 ${formatMonitorDb(_peakDb)}',
                  key: const ValueKey('field-monitor-peak-text'),
                  textAlign: TextAlign.end,
                  style: StType.caption,
                ),
              ),
            ],
          ),
          const Divider(height: StSpace.lg, color: StColors.line),
          Text(
            '预放大增益 ${_gainDb.round()} dB',
            style: StType.label,
          ),
          Slider(
            key: const ValueKey('field-monitor-gain-slider'),
            value: _gainDb,
            min: 0,
            max: 42,
            divisions: 42,
            activeColor: StColors.accentHi,
            inactiveColor: StColors.track,
            label: '${_gainDb.round()} dB',
            onChanged: _busy ? null : (v) => _updateParam(gain: v),
          ),
          Text(
            '底噪抑制阈值 ${_noiseGateDb.round()} dB',
            style: StType.label,
          ),
          Slider(
            key: const ValueKey('field-monitor-gate-slider'),
            value: _noiseGateDb,
            min: -80,
            max: -25,
            divisions: 55,
            activeColor: StColors.accentHi,
            inactiveColor: StColors.track,
            label: '${_noiseGateDb.round()} dB',
            onChanged: _busy ? null : (v) => _updateParam(gate: v),
          ),
          if (_mode == FieldMonitorMode.monitor) ...[
            Text(
              '外放音量 ${(_monitorGain * 100).round()}%',
              style: StType.label,
            ),
            Slider(
              key: const ValueKey('field-monitor-volume-slider'),
              value: _monitorGain,
              min: 0,
              max: 2,
              divisions: 20,
              activeColor: StColors.accentHi,
              inactiveColor: StColors.track,
              label: '${(_monitorGain * 100).round()}%',
              onChanged: _busy ? null : (v) => _updateParam(volume: v),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: StSpace.xs),
              child: Text(
                '提示：外放时请让手机远离出声处；插上耳机可避免啸叫与回响（自动改用耳机听、仍用手机内置麦克风拾音）。',
                style: StType.caption.copyWith(color: StColors.warning),
              ),
            ),
          ],
          const Divider(height: StSpace.lg, color: StColors.line),
          const Text(
            '降噪与提电平（离线录音后处理）',
            style: StType.label,
          ),
          const SizedBox(height: StSpace.xs),
          Wrap(
            spacing: StSpace.xs,
            runSpacing: StSpace.xs,
            children: [
              _presetChip(
                label: '轻度',
                selected: _noiseReductionDb <= 10,
                onSelected: _enhancing ? null : () => setState(() {
                  _noiseReductionDb = 8;
                  _targetLevelDb = -14;
                }),
              ),
              _presetChip(
                label: '人声增强',
                selected: _noiseReductionDb > 10 && _noiseReductionDb < 23,
                onSelected: _enhancing ? null : () => setState(() {
                  _noiseReductionDb = 18;
                  _targetLevelDb = -16;
                }),
              ),
              _presetChip(
                label: '极限抓弱声',
                selected: _noiseReductionDb >= 23,
                onSelected: _enhancing ? null : () => setState(() {
                  _noiseReductionDb = 26;
                  _targetLevelDb = -14;
                }),
              ),
            ],
          ),
          const SizedBox(height: StSpace.xs),
          Text(
            '降噪深度 ${_noiseReductionDb.round()} dB',
            style: StType.label,
          ),
          Slider(
            key: const ValueKey('field-monitor-nr-slider'),
            value: _noiseReductionDb,
            min: 0,
            max: 36,
            divisions: 36,
            activeColor: StColors.accentHi,
            inactiveColor: StColors.track,
            label: '${_noiseReductionDb.round()} dB',
            onChanged: _enhancing ? null : (v) => setState(() => _noiseReductionDb = v),
          ),
          Text(
            '提电平目标 ${_targetLevelDb.round()} dBFS',
            style: StType.label,
          ),
          Slider(
            key: const ValueKey('field-monitor-target-slider'),
            value: _targetLevelDb,
            min: -24,
            max: -8,
            divisions: 16,
            activeColor: StColors.accentHi,
            inactiveColor: StColors.track,
            label: '${_targetLevelDb.round()} dBFS',
            onChanged: _enhancing ? null : (v) => setState(() => _targetLevelDb = v),
          ),
          SwitchListTile(
            key: const ValueKey('field-monitor-auto-enhance'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            activeThumbColor: StColors.accentHi,
            activeTrackColor: StColors.accentTint,
            inactiveThumbColor: StColors.textTertiary,
            inactiveTrackColor: StColors.track,
            trackOutlineColor: const WidgetStatePropertyAll(StColors.line),
            title: const Text(
              '停止后自动生成降噪增强版',
              style: StType.label,
            ),
            value: _autoEnhance,
            onChanged: _enhancing ? null : (v) => setState(() => _autoEnhance = v),
          ),
          const SizedBox(height: StSpace.sm),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton.icon(
              key: const ValueKey('field-monitor-toggle'),
              onPressed: _busy ? null : _toggle,
              style: FilledButton.styleFrom(
                backgroundColor: _running ? StColors.danger : StColors.ok,
                foregroundColor: _running ? StColors.foreground : StColors.background,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(StRadius.md),
                ),
              ),
              icon: Icon(_running ? Icons.stop_rounded : Icons.hearing_rounded),
              label: Text(
                _busy
                    ? '请稍候…'
                    : (_running
                          ? '停止并保存录音'
                          : (_mode == FieldMonitorMode.monitor ? '开始监听并录音' : '开始纯录音')),
                style: StType.button.copyWith(
                  color: _running ? StColors.foreground : StColors.background,
                ),
              ),
            ),
          ),
          if (_enhancing) ...[
            const SizedBox(height: StSpace.sm),
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: StColors.accentHi,
                    backgroundColor: StColors.track,
                  ),
                ),
                const SizedBox(width: StSpace.sm),
                Expanded(
                  child: Text(
                    '正在做 FFT 频谱降噪与提电平…',
                    key: const ValueKey('field-monitor-enhancing'),
                    style: StType.caption.copyWith(color: StColors.accentText),
                  ),
                ),
              ],
            ),
          ],
          if (_lastSavedPath != null) ...[
            const SizedBox(height: StSpace.sm),
            Text(
              '录音已保存至本机：${_shortPath(_lastSavedPath!)}',
              key: const ValueKey('field-monitor-saved-path'),
              style: StType.caption,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: StSpace.xs),
            Text(
              _error!,
              key: const ValueKey('field-monitor-error'),
              style: StType.caption.copyWith(color: StColors.danger),
            ),
          ],
          if (_recordings.isNotEmpty) ...[
            const Divider(height: StSpace.lg, color: StColors.line),
            Text(
              '本机录音（最近 ${_recordings.length > 10 ? 10 : _recordings.length} 段）',
              key: const ValueKey('field-monitor-recordings-title'),
              style: StType.label,
            ),
          const SizedBox(height: StSpace.xs),
            for (final item in _recordings.take(10))
              ListTile(
                key: ValueKey('recording-row-${item['path']}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  _playingPath == item['path']
                      ? Icons.stop_circle_outlined
                      : (item['isEnhanced'] == true ? Icons.auto_fix_high_rounded : Icons.play_circle_outline),
                  color: item['isEnhanced'] == true ? StColors.ok : StColors.accentText,
                ),
                title: Text(
                  '${item['isEnhanced'] == true ? '[降噪增强] ' : '[原声] '}${item['name'] ?? ''}',
                  style: StType.caption.copyWith(color: StColors.foreground),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _formatBytes((item['sizeBytes'] as num?)?.toInt() ?? 0),
                  style: StType.caption,
                ),
                onTap: () => _togglePlay(item['path'].toString()),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (item['isEnhanced'] != true)
                      IconButton(
                        key: ValueKey('enhance-btn-${item['path']}'),
                        icon: const Icon(
                          Icons.graphic_eq_rounded,
                          size: 20,
                          color: StColors.accentText,
                        ),
                        tooltip: '降噪提电平',
                        onPressed: _enhancing ? null : () => _runEnhance(item['path'].toString()),
                      ),
                    IconButton(
                      icon: const Icon(
                        Icons.ios_share_rounded,
                        size: 20,
                        color: StColors.mutedForeground,
                      ),
                      tooltip: '导出录音',
                      onPressed: () => _share(item['path'].toString()),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _restartInNewMode(FieldMonitorMode next) async {
    try {
      await _service.stop(reason: '切换监听模式');
      final snapshot = await _service.start(
        mode: next,
        gainDb: _gainDb,
        noiseGateDb: _noiseGateDb,
        monitorGain: _monitorGain,
      );
      if (!mounted) return;
      setState(() {
        _mode = next;
        _applySnapshot(snapshot);
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = '切换模式失败：$e';
      });
    }
  }

  String _shortPath(String full) {
    final idx = full.lastIndexOf('field-recordings');
    if (idx >= 0) return full.substring(idx);
    return full;
  }

  Widget _presetChip({
    required String label,
    required bool selected,
    required VoidCallback? onSelected,
  }) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      backgroundColor: StColors.chipSurface,
      selectedColor: StColors.accentTint,
      disabledColor: StColors.backgroundAlt,
      checkmarkColor: StColors.accentText,
      side: BorderSide(color: selected ? StColors.accentSoft : StColors.line),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(StRadius.pill),
      ),
      labelStyle: StType.caption.copyWith(
        color: selected ? StColors.accentText : StColors.mutedForeground,
      ),
      onSelected: onSelected == null ? null : (_) => onSelected(),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}

class _LevelBar extends StatelessWidget {
  const _LevelBar({required this.label, required this.db, required this.color});

  final String label;
  final double db;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: StType.caption),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(StRadius.sm),
          child: LinearProgressIndicator(
            value: normalizeMeterLevel(db),
            minHeight: 8,
            backgroundColor: StColors.track,
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}
