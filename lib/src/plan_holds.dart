import 'outbox.dart';

/// The team's plan can refuse a report (month used up, app paused). While it
/// does, the other reports for the same app would be refused the same way,
/// so they wait with it instead of each sending its bytes to hear "no".
class PlanHolds {
  PlanHolds(this._outbox, this._claimed);

  final Future<ReportOutbox?> Function() _outbox;

  /// Reports the open capture flow handles itself; they are left alone.
  final Set<String> _claimed;

  /// Some saved report waits for the plan; until one does (once scanned), a
  /// send never lists the outbox to wake them.
  bool active = false;
  bool _scanned = false;

  /// Records what a drain pass observed on disk.
  void markScanned(bool hasHeld) {
    _scanned = true;
    active = hasHeld;
  }

  /// The plan refused [refused] while the tester watched: the other saved
  /// reports for the same app wait as long.
  Future<void> holdOthers(PendingReport refused) async {
    final outbox = await _outbox();
    if (outbox == null) return;
    for (final other in await outbox.pending()) {
      if (other.name == refused.name || other.sent) continue;
      if (_claimed.contains(other.name) || !other.sameDestination(refused)) {
        continue;
      }
      await other.waitLike(refused);
    }
  }

  /// [sent] went out: if reports for the same app were waiting for the
  /// plan, the plan lets them in again (the month reset or the team
  /// upgraded), so they are due now. True when it woke any.
  Future<bool> wake(PendingReport sent) async {
    if (_scanned && !active) return false;
    final outbox = await _outbox();
    if (outbox == null) return false;
    var woke = false;
    var remainingHeld = false;
    for (final other in await outbox.pending()) {
      if (other.sent || !other.waitsForPlan || other.name == sent.name) {
        continue;
      }
      if (_claimed.contains(other.name) || !other.sameDestination(sent)) {
        remainingHeld = true;
        continue;
      }
      await other.retryNow();
      woke = true;
    }
    _scanned = true;
    active = remainingHeld;
    return woke;
  }
}
