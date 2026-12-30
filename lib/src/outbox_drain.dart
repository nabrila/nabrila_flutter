import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'envelope.dart' show buildShareLink;
import 'guard.dart';
import 'background.dart';
import 'network_wake.dart';
import 'outbox.dart';
import 'plan_holds.dart';
import 'report_types.dart';
import 'uploader.dart';

/// Told about every report the server made, with the key that opens it.
typedef OnReportSent = void Function(
  UploadResult result,
  List<int> key,
  String endpoint,
  String appKey,
);

/// Sends, in the background, every saved report that is due (D28): when the
/// app starts, when it comes back to the foreground, and on a timer that
/// follows the next report waiting. Those delayed only by the network also go
/// before their time ([NetworkWake]). Reports the open capture flow handles
/// itself are [claimed] and left alone. Whatever went out and whose link the
/// tester has not seen is announced in [delivered].
class OutboxDrain {
  OutboxDrain({
    required this.client,
    required this.keepKeyOnDevice,
    required this.onSent,
    required this._outbox,
    required this._clock,
    required Random random,
  }) : _network = NetworkWake(_clock, random) {
    plan = PlanHolds(_outbox, claimed);
  }

  final http.Client client;
  final bool keepKeyOnDevice;
  final OnReportSent? onSent;
  final Future<ReportOutbox?> Function() _outbox;
  final DateTime Function() _clock;

  final Set<String> claimed = {};
  final Set<String> discardedClaimed = {};
  late final PlanHolds plan;
  final NetworkWake _network;

  /// Reports that went out after the tester closed the flow (or before the
  /// app was closed) and whose link nobody has seen yet.
  final ValueNotifier<List<UploadResult>> delivered = ValueNotifier(const []);
  final Map<String, PendingReport> _unseen = {};

  /// Bumped by [reset]. An upload that started in an earlier epoch does not
  /// write its result back: a discard always wins.
  int epoch = 0;

  Future<void>? _running;
  bool _drainAgain = false;
  bool _closed = false;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  /// Starts the drain: now, on every return to the foreground, and when the
  /// next waiting report is due.
  void start() {
    _closed = false;
    _lifecycle ??= AppLifecycleListener(onResume: _wakeQuietly);
    _wakeQuietly();
  }

  void _wakeQuietly() => unawaited(SdkGuard.runAsync('drain', wake));

  /// The app was opened or came back to the foreground: a drain that also
  /// tries the reports delayed only by the network, at most once every few
  /// minutes ([NetworkWake.floor]) while it keeps failing.
  Future<void> wake() {
    _network.request();
    return drain();
  }

  /// A drain no one waits for: whatever goes wrong in it stops in the guard.
  void _drainQuietly() => unawaited(SdkGuard.runAsync('drain', drain));

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _lifecycle?.dispose();
    _lifecycle = null;
  }

  /// A discard: stops the timer and forgets the links not seen yet.
  void reset() {
    _timer?.cancel();
    _timer = null;
    epoch++;
    discardedClaimed.addAll(claimed);
    delivered.value = const [];
    _unseen.clear();
  }

  /// The capture flow closed: its report, if still waiting, now belongs to
  /// the drain (or is deleted when [reset] invalidated it while claimed).
  void release(PendingReport? pending) {
    if (pending == null || !claimed.remove(pending.name)) return;
    if (discardedClaimed.remove(pending.name)) {
      unawaited(quietly(pending.remove));
      return;
    }
    _drainQuietly();
  }

  /// The tester saw (copied, shared or closed) the link of [result].
  Future<void> seen(UploadResult result, {bool dismiss = false}) async {
    if (dismiss) {
      delivered.value = delivered.value.where((r) => r != result).toList();
    }
    final pending = _unseen.remove(result.id);
    if (pending != null) await quietly(() => pending.update(shown: true));
  }

  /// [sent] went out while the tester watched: reports the plan held for the
  /// same app are due now.
  Future<void> wakeHeld(PendingReport sent) async {
    if (await plan.wake(sent)) _drainSoon();
  }

  /// A report reached [endpoint] while the tester watched: the ones the
  /// network delayed go now.
  void reachedWatched(String endpoint) {
    if (_network.reachedWatched(endpoint)) _drainSoon();
  }

  /// Records why [pending] did not go out, on disk and for the reports
  /// waiting with it.
  Future<void> failed(
    PendingReport pending,
    UploadException e, {
    bool early = false,
  }) {
    final limited = e.failure == UploadFailure.rateLimited;
    _network.failed(
      pending,
      e.waitsForPlan ? null : e.retryAfter,
      early: early,
      limited: limited,
    );
    // Its turn came while the key was over its limit: it waits for room, not
    // for a longer backoff.
    if (limited && !early && pending.waitsForNetwork) {
      return pending.failed(retryAfter: _network.floorLeft, early: true);
    }
    return pending.failed(
      retryAfter: e.retryAfter,
      waitsForPlan: e.waitsForPlan,
      network: e.failure == UploadFailure.network,
      early: early,
    );
  }

  void _drainSoon() {
    if (_running != null) {
      _drainAgain = true;
    } else {
      _drainQuietly();
    }
  }

  /// Sends every waiting report that is due (or that [NetworkWake] lets go
  /// early), oldest first. A call during a running drain makes it go round
  /// once more and waits for it.
  Future<void> drain() {
    if (_closed || SdkGuard.isOff) return Future.value();
    final running = _running;
    if (running != null) {
      _drainAgain = true;
      return running;
    }
    return _running = runInBackground(_drainLoop)
        .whenComplete(() => _running = null);
  }

  Future<void> _drainLoop() async {
    do {
      _drainAgain = false;
      try {
        await _drainOnce();
      } on Object catch (e) {
        debugPrint('nabrila: outbox drain failed: $e');
      }
      if (_drainAgain && !_closed && !SdkGuard.isOff) continue;
      await quietly(_scheduleNext);
    } while (_drainAgain && !_closed && !SdkGuard.isOff);
  }

  Future<void> _drainOnce() async {
    final before = epoch;
    final outbox = await _outbox();
    if (outbox == null || _closed || SdkGuard.isOff || before != epoch) return;
    final all = await outbox.pending();
    if (_closed || SdkGuard.isOff || before != epoch) return;
    // Reports the plan holds back (still waiting from an earlier round, or
    // refused in this one): the others for the same app would be refused
    // too, so they wait with them, whatever order they come in.
    final now = _clock();
    final held = [
      for (final p in all)
        if (!p.sent && p.waitsForPlan && !p.dueAt(now)) p,
    ];
    plan.markScanned(held.isNotEmpty);
    for (final pending in _network.begin(all)) {
      if (_closed || SdkGuard.isOff || before != epoch) return;
      if (claimed.contains(pending.name)) continue;
      if (!pending.sent) {
        final like = held
            .where((h) => h != pending && pending.sameDestination(h))
            .firstOrNull;
        if (like != null) {
          if (pending.dueAt(_clock())) {
            await quietly(() => pending.waitLike(like));
          }
          continue;
        }
      }
      final early = !pending.dueAt(_clock()) && _network.allows(pending);
      // One odd report never stops the others.
      try {
        if (!await _drainOne(pending, held, early: early)) return;
      } on Object catch (e) {
        if (before != epoch) return;
        debugPrint('nabrila: could not send a saved report: $e');
        if (early && !pending.sent) continue;
        try {
          await pending.failed();
        } on Object {
          // Read-only disk: it is tried again next time anyway.
        }
      }
    }
  }

  /// Handles one waiting report. False when the network is down and the
  /// round should stop. A report the plan refuses is added to [held].
  Future<bool> _drainOne(
    PendingReport pending,
    List<PendingReport> held, {
    required bool early,
  }) async {
    if (pending.sent) {
      if (!pending.shown) _announce(pending);
      if (pending.keyPending && pending.dueAt(_clock())) {
        await _storeKeyLater(pending);
      }
      return true;
    }
    if (!early && !pending.dueAt(_clock())) return true;
    final before = epoch;
    // A locked file (iOS before the first unlock) throws here and is tried
    // again later; it is not deleted.
    final sealed = await pending.load();
    if (_closed || before != epoch) return true;
    try {
      if (_network.mustAsk(pending.endpoint, early: early)) {
        _network.count();
        await askForRoom(
          client: client,
          endpoint: pending.endpoint,
          appKey: pending.appKey,
          clock: _clock,
        );
        if (_closed || SdkGuard.isOff || before != epoch) return true;
        _network.hasRoom(pending.endpoint);
      }
      _network.count();
      final result = await uploadReport(
        client: client,
        endpoint: pending.endpoint,
        appKey: pending.appKey,
        sealed: sealed,
        keepKeyOnDevice: keepKeyOnDevice,
        saved: true,
        clock: _clock,
      );
      if (before != epoch) return true;
      onSent?.call(result, sealed.key, pending.endpoint, pending.appKey);
      await pending.markSent(
        id: result.id,
        expiresAt: result.expiresAt,
        held: result.held,
        keyStoredOnServer: result.keyStoredOnServer,
        keyPending: result.keyCustodyFailed,
        keyToken: result.keyToken,
        shown: pending.alreadyHas(result.id, held: result.held),
      );
      if (_closed || before != epoch) return true;
      if (!pending.shown) _announce(pending);
      if (_network.reachedInPass(pending.endpoint)) _drainAgain = true;
      await wakeHeld(pending);
    } on UploadException catch (e) {
      if (before != epoch) return true;
      if (!e.retryable) {
        await pending.remove();
        return true;
      }
      await failed(pending, e, early: early);
      if (e.waitsForPlan) {
        plan.active = true;
        held.add(pending);
      }
      // Still no network: the others would fail the same way.
      if (e.failure == UploadFailure.network) return false;
    }
    return true;
  }

  /// Shows the link of a report sent in the background, once.
  void _announce(PendingReport pending) {
    final id = pending.sentId!;
    if (_unseen.containsKey(id)) return;
    _unseen[id] = pending;
    delivered.value = [
      ...delivered.value,
      UploadResult(
        id: id,
        link: buildShareLink(
          id: id,
          key: pending.key,
          origin: pending.endpoint,
        ),
        expiresAt: pending.expiresAt,
        held: pending.held,
        keyStoredOnServer: pending.keyStoredOnServer,
        keyCustodyFailed: pending.keyPending,
        linkChanged: pending.earlyId != null && pending.earlyId != id,
      ),
    ];
  }

  /// The team plan keeps the key, and the first try to give it failed. It
  /// is tried again with the permission the upload got; without one (or
  /// when the app now keeps keys on the phone) it is not sent.
  Future<void> _storeKeyLater(PendingReport pending) async {
    final token = pending.keyToken;
    if (token == null || keepKeyOnDevice) {
      debugPrint('nabrila: the key of ${pending.sentId} stays on the phone.');
      await pending.update(keyPending: false);
      return;
    }
    final before = epoch;
    final outcome = await storeKey(
      client: client,
      endpoint: pending.endpoint,
      appKey: pending.appKey,
      id: pending.sentId!,
      key: pending.key,
      keyToken: token,
    );
    if (before != epoch) return;
    switch (outcome) {
      case KeyUpload.stored:
        await pending.update(keyPending: false, keyStoredOnServer: true);
      case KeyUpload.refused:
        debugPrint('nabrila: the server refused the key of ${pending.sentId}.');
        await pending.update(keyPending: false);
      case KeyUpload.failed:
        await pending.failed();
    }
  }

  Future<void> _scheduleNext() async {
    _timer?.cancel();
    _timer = null;
    final outbox = await _outbox();
    if (outbox == null || _closed || SdkGuard.isOff) return;
    final waiting = (await outbox.pending()).where(
      (p) => !claimed.contains(p.name) && (!p.sent || p.keyPending),
    );
    if (waiting.isEmpty || _closed) return;
    final next = waiting
        .map((p) => p.nextAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    var wait = next.difference(_clock().toUtc());
    final early = _network.wait;
    if (early != null && early < wait) wait = early;
    if (wait < const Duration(seconds: 5)) wait = const Duration(seconds: 5);
    if (wait > PendingReport.maxWait) wait = PendingReport.maxWait;
    _timer = Timer(wait, _drainQuietly);
  }
}
