import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../port/port_native_channels.dart';
import '../port/port_session_store.dart';
import 'port_session_login_panel.dart';
import 'voice_lock_controller.dart';
import 'voice_lock_platform.dart';

/// Wraps the whole app. While the gate voice lock is locked it paints a
/// full-screen lock view above every route, absorbs all pointer input to the
/// app underneath, removes the app underneath from focus and semantics, and
/// consumes the Android back button.
class GateVoiceLockHost extends StatefulWidget {
  const GateVoiceLockHost({super.key, required this.child, this.controller});

  final Widget child;
  final GateVoiceLockController? controller;

  @override
  State<GateVoiceLockHost> createState() => _GateVoiceLockHostState();
}

class _GateVoiceLockHostState extends State<GateVoiceLockHost>
    with WidgetsBindingObserver {
  late final GateVoiceLockController _c =
      widget.controller ?? GateVoiceLockController.instance;
  bool _pinned = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _c.addListener(_onLockChanged);
    if (!_c.isLoaded) {
      _c.load();
    } else {
      _syncPlatformLock();
    }
    unawaited(PortSessionStore.instance.load());
  }

  /// Windows: locked means the kiosk window (fullscreen, always on top,
  /// cannot be minimised or closed) is on; unlocked means it is off.
  void _syncPlatformLock() {
    final locked = _c.isLocked;
    if (locked && !_pinned) {
      _pinned = true;
      unawaited(VoiceLockPlatform.startPinning());
      if (_isWindows) unawaited(PortNativeChannels.setKioskLock(locked: true));
    } else if (!locked && _pinned) {
      _pinned = false;
      unawaited(VoiceLockPlatform.stopPinning());
      if (_isWindows) unawaited(PortNativeChannels.setKioskLock(locked: false));
    }
  }

  static bool get _isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  @override
  void dispose() {
    _c.removeListener(_onLockChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onLockChanged() {
    if (!mounted) return;
    setState(() {});
    _syncPlatformLock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _c.onAppBackgrounded();
      case AppLifecycleState.resumed:
        _c.onAppResumed();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  Future<bool> didPopRoute() async {
    // Android back must not dismiss the lock.
    return _c.isLocked;
  }

  @override
  Widget build(BuildContext context) {
    final locked = _c.isLocked;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _c.noteActivity(),
      child: Stack(
        textDirection: TextDirection.ltr,
        children: [
          ExcludeFocus(
            excluding: locked,
            child: ExcludeSemantics(
              excluding: locked,
              child: IgnorePointer(ignoring: locked, child: widget.child),
            ),
          ),
          if (locked)
            Positioned.fill(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: GateVoiceLockView(controller: _c),
              ),
            ),
        ],
      ),
    );
  }
}

/// Full-screen lock view.
class GateVoiceLockView extends StatefulWidget {
  const GateVoiceLockView({super.key, required this.controller});

  final GateVoiceLockController controller;

  @override
  State<GateVoiceLockView> createState() => _GateVoiceLockViewState();
}

class _GateVoiceLockViewState extends State<GateVoiceLockView> {
  String _message = 'Gate 已锁定。请读出你设置的口令。';
  bool _listening = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.controller.backoffRemaining > Duration.zero) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_listening) return;
    setState(() {
      _listening = true;
      _message = '正在听，请读出口令…';
    });
    final result = await widget.controller.listenAndUnlock();
    if (!mounted) return;
    setState(() {
      _listening = false;
      _message = result.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final wait = widget.controller.backoffRemaining;
    final blocked = wait > Duration.zero || _listening;
    return PopScope(
      canPop: false,
      child: Material(
        key: const ValueKey('gate-voice-lock-view'),
        color: const Color(0xFF14110F),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 64,
                      color: Colors.white,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Gate 声音锁',
                      key: ValueKey('gate-voice-lock-title'),
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      wait > Duration.zero
                          ? '尝试次数过多，请 ${wait.inSeconds + 1} 秒后再试'
                          : _message,
                      key: const ValueKey('gate-voice-lock-message'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      key: const ValueKey('gate-voice-lock-unlock'),
                      onPressed: blocked ? null : _unlock,
                      icon: Icon(
                        _listening ? Icons.graphic_eq : Icons.mic_none_rounded,
                      ),
                      label: Text(_listening ? '正在听…' : '读口令开锁'),
                    ),
                    const SizedBox(height: 16),
                    ListenableBuilder(
                      listenable: PortSessionStore.instance,
                      builder: (context, _) =>
                          PortSessionStore.instance.isSignedIn
                          ? const SizedBox.shrink()
                          : const PortSessionLoginPanel(
                              dark: true,
                              compact: true,
                            ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '识别方式：${widget.controller.speech.description}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
