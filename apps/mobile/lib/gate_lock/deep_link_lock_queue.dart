import '../port/incoming_verification.dart';
import 'voice_lock_controller.dart';

/// Holds incoming `vincham://` verification deep links while the gate voice
/// lock is locked (or its stored state is not loaded yet), and releases them
/// in arrival order once gate is unlocked.
///
/// Without this, a deep link pushed the Port verify page underneath the lock
/// screen, and that page started recording while gate was still locked.
class DeepLinkLockQueue {
  DeepLinkLockQueue({
    required this.controller,
    required this.open,
    this.maxPending = 8,
  }) {
    controller.addListener(_onLockChanged);
  }

  final GateVoiceLockController controller;
  final void Function(IncomingVerification incoming) open;
  final int maxPending;

  final List<IncomingVerification> _pending = <IncomingVerification>[];

  /// Number of deep links waiting for unlock.
  int get pendingCount => _pending.length;

  /// True while deep links must wait: lock state unknown, or gate locked.
  bool get isHolding => !controller.isLoaded || controller.isLocked;

  /// Opens [incoming] now, or queues it while gate is locked.
  void handle(IncomingVerification incoming) {
    if (isHolding) {
      if (_pending.length >= maxPending) _pending.removeAt(0);
      _pending.add(incoming);
      return;
    }
    open(incoming);
  }

  void _onLockChanged() {
    if (isHolding || _pending.isEmpty) return;
    final ready = List<IncomingVerification>.of(_pending);
    _pending.clear();
    for (final incoming in ready) {
      // Re-lock in between (unlikely) puts the rest back in the queue.
      if (isHolding) {
        _pending.add(incoming);
      } else {
        open(incoming);
      }
    }
  }

  void dispose() {
    controller.removeListener(_onLockChanged);
    _pending.clear();
  }
}
