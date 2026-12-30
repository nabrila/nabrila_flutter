import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'background.dart';
import 'early_link.dart';
import 'envelope.dart';
import 'jitter.dart';
import 'native_channel.dart';
import 'outbox.dart';
import 'outbox_drain.dart';
import 'report_types.dart';
import 'uploader.dart';

/// Sends reports so that none is lost (D28): each one is written to the
/// [ReportOutbox] before its first attempt and deleted only when the server
/// confirms it (and the tester saw its link) or refuses it for good. A
/// refusal of the team's plan (month used up, app paused) is not for good:
/// the report waits for the 1st or for the team to change its plan.
/// Whatever could not go out is tried again when the app starts, when it
/// comes back to the foreground, when another report reaches the server, and
/// on a growing timer while it stays open (the [OutboxDrain]).
class ReportDelivery {
  ReportDelivery({
    required this.client,
    required this.endpoint,
    required this.appKey,
    Future<Directory?> Function()? storageDir,
    DateTime Function()? clock,
    Future<void> Function(Duration)? sleep,
    OnReportSent? onSent,
    this.linkAtSend,
    this._startTimer = Timer.new,
    this.keepKeyOnDevice = false,
    Random? random,
  }) : _random = random ?? Random(),
       _storageDir = storageDir ?? defaultStorageDir,
       _clock = clock ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed,
       _onSent = onSent {
    _drain = OutboxDrain(
      client: client,
      keepKeyOnDevice: keepKeyOnDevice,
      onSent: onSent,
      outbox: _outboxOnce,
      clock: _clock,
      random: _random,
    );
  }

  final http.Client client;
  final String endpoint;
  final String appKey;

  /// The key never leaves the phone, even if the plan keeps keys.
  final bool keepKeyOnDevice;

  /// Whether the server lets a link be shown before its report arrives
  /// ([RemoteConfig.linkAtSend]). Null means no.
  final Future<bool> Function()? linkAtSend;
  final StartTimer _startTimer;

  /// Reports being sent while the tester watches, and those of them whose
  /// flow closed meanwhile: they go to the drain only when the upload ends,
  /// or the same report would go up twice.
  final Set<String> _sending = {};
  final Set<String> _released = {};
  final Future<Directory?> Function() _storageDir;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;
  final Random _random;
  final OnReportSent? _onSent;
  late final OutboxDrain _drain;
  Future<ReportOutbox?>? _outbox;

  /// Reports that went out after the tester closed the flow (or before the
  /// app was closed) and whose link nobody has seen yet. The scope shows
  /// them until [seen] is called.
  ValueNotifier<List<UploadResult>> get delivered => _drain.delivered;

  /// Quick retries inside one send, only after failures that came fast
  /// (no route, connection reset): a timeout already waited long enough.
  static const List<Duration> quickRetries = [
    Duration(seconds: 1),
    Duration(seconds: 3),
  ];

  /// Starts the background drain.
  void start() => _drain.start();

  void dispose() => _drain.dispose();

  /// Sends every waiting report that is due, oldest first.
  Future<void> drain() => _drain.drain();

  /// The app was opened or came back to the foreground.
  Future<void> wake() => _drain.wake();

  /// Deletes every saved report and every link not seen yet.
  Future<void> discardAll() async {
    _drain.reset();
    final outbox = await _outboxOnce();
    if (outbox == null) return;
    for (final pending in await outbox.pending()) {
      if (_drain.claimed.contains(pending.name)) continue;
      await quietly(pending.remove);
    }
  }

  /// The whole of sending one report while the tester watches, in the order
  /// that loses none: seal it (once, with [seal]), write it to disk, send it,
  /// and let go of it when it is no longer ours to retry.
  ///
  /// A [shipment] that comes back with `saved` stays on the phone and goes
  /// out on its own; the same [shipment] sent again reuses its sealed bytes
  /// and its saved copy, so a retry never makes a second, different report.
  /// An envelope over the cap answers `tooLarge`; any other error from [seal]
  /// (the drawings lost, say) reaches the caller.
  ///
  /// [onEarlyLink] gets the link before the report arrives (D57), at most once
  /// per call: only when the server allows it ([linkAtSend]), the report is on
  /// disk, no plan holds this phone's reports, and the upload is really on its
  /// way ([UploadGoing]). Otherwise the link comes with the outcome, as always.
  Future<DeliveryOutcome> send(
    ReportShipment shipment,
    Future<SealedReport> Function() seal, {
    void Function(EarlyLink early)? onEarlyLink,
    // The person may leave the app right after Send: iOS is asked for the time
    // from here, or the report would not be on the phone yet.
  }) => runInBackground(() => _send(shipment, seal, onEarlyLink));

  Future<DeliveryOutcome> _send(
    ReportShipment shipment,
    Future<SealedReport> Function() seal,
    void Function(EarlyLink early)? onEarlyLink,
  ) async {
    final SealedReport sealed;
    try {
      sealed = shipment.sealed ??= await seal();
    } on EnvelopeTooLargeException {
      return const DeliveryOutcome.failed(UploadFailure.tooLarge, saved: false);
    }
    // On disk before the first byte goes out: a cut, a timeout or the app
    // being closed never loses the report.
    shipment.pending ??= await keep(sealed);
    final pending = shipment.pending;
    if (shipment.closed && pending != null) {
      // Closed while it was being made: they are told when it is out.
      _released.add(pending.name);
    }
    final going = onEarlyLink == null || shipment.closed
        ? null
        : _earlyLink(shipment, onEarlyLink);
    final DeliveryOutcome outcome;
    try {
      outcome = await deliver(sealed, shipment.pending, going: going);
    } finally {
      going?.stop();
    }
    if (!outcome.saved) {
      release(shipment.pending);
      shipment.pending = null;
    } else if (shipment.closed) {
      release(shipment.pending);
    }
    return outcome;
  }

  /// Gets the early link of [shipment] ready beside its upload, which does not
  /// wait for it. Null when there is nothing to show before the answer.
  UploadGoing? _earlyLink(
    ReportShipment shipment,
    void Function(EarlyLink early) show,
  ) {
    final allowed = linkAtSend;
    final pending = shipment.pending;
    if (allowed == null || pending == null || _drain.plan.active) return null;
    final epoch = _drain.epoch;
    final ready = () async {
      try {
        return shipment.early ??
            (await allowed()
                ? await EarlyLink.of(
                    shipment.sealed!,
                    endpoint: pending.endpoint,
                    sealedAt: pending.createdAt,
                  )
                : null);
      } on Object {
        return null;
      }
    }();
    bool gone() =>
        shipment.closed ||
        epoch != _drain.epoch ||
        !_sending.contains(pending.name);
    return UploadGoing(() async {
      final early = await ready;
      if (early == null || gone() || _drain.plan.active) return;
      try {
        // On disk first: after a restart nobody is told of a link they have.
        await pending.keepEarlyId(early.id);
      } on Object {
        pending.earlyId = null;
        return;
      }
      if (gone()) {
        // Closed in between: they never saw it.
        if (shipment.early == null) {
          await quietly(() => pending.keepEarlyId(null));
        }
        return;
      }
      shipment.early = early;
      show(early);
    }, startTimer: _startTimer);
  }

  /// The capture flow closed. Its report, if still waiting, now belongs to the
  /// drain, once the upload that is running ends. With [linkTaken] false the
  /// tester left without the early link: they are told when the report is out.
  void close(ReportShipment shipment, {required bool linkTaken}) {
    shipment.closed = true;
    final pending = shipment.pending;
    if (pending == null) return;
    if (!linkTaken && pending.earlyId != null) {
      unawaited(quietly(() => pending.keepEarlyId(null)));
    }
    release(pending);
  }

  /// Writes [sealed] to disk before it is sent. Null when the disk refuses
  /// (full, no storage): the send still happens, it just cannot survive a
  /// cut.
  Future<PendingReport?> keep(SealedReport sealed) async {
    final epoch = _drain.epoch;
    try {
      final outbox = await _outboxOnce();
      final pending = await outbox?.add(
        sealed,
        appKey: appKey,
        endpoint: endpoint,
      );
      if (pending != null) {
        _drain.claimed.add(pending.name);
        if (epoch != _drain.epoch) _drain.discardedClaimed.add(pending.name);
      }
      return pending;
    } on Object catch (e) {
      debugPrint('nabrila: could not keep the report on disk: $e');
      return null;
    }
  }

  /// Sends [sealed], already kept as [pending], while the tester watches.
  /// A failure that may pass leaves it on disk for the drain; a refusal
  /// deletes it.
  Future<DeliveryOutcome> deliver(
    SealedReport sealed,
    PendingReport? pending, {
    UploadGoing? going,
  }) async {
    if (pending == null) return _deliver(sealed, pending, going);
    _sending.add(pending.name);
    try {
      return await _deliver(sealed, pending, going);
    } finally {
      _sending.remove(pending.name);
      if (_released.remove(pending.name)) _drain.release(pending);
    }
  }

  Future<DeliveryOutcome> _deliver(
    SealedReport sealed,
    PendingReport? pending,
    UploadGoing? going,
  ) async {
    if (pending != null && _drain.discardedClaimed.remove(pending.name)) {
      await quietly(pending.remove);
      return const DeliveryOutcome.failed(UploadFailure.network, saved: false);
    }
    final epoch = _drain.epoch;
    try {
      final result = await _sendWithQuickRetries(
        sealed,
        pending?.appKey ?? appKey,
        pending?.endpoint ?? endpoint,
        going,
      );
      if (epoch != _drain.epoch) {
        if (pending != null) _drain.discardedClaimed.remove(pending.name);
        await quietly(() async => pending?.remove());
        return DeliveryOutcome.sent(result);
      }
      _onSent?.call(
        result,
        sealed.key,
        pending?.endpoint ?? endpoint,
        pending?.appKey ?? appKey,
      );
      // The tester sees the link now; only a key still to store keeps it. One
      // who closed the flow meanwhile sees it only if they already have it.
      await quietly(
        () async => pending?.markSent(
          id: result.id,
          expiresAt: result.expiresAt,
          held: result.held,
          keyStoredOnServer: result.keyStoredOnServer,
          keyPending: result.keyCustodyFailed,
          keyToken: result.keyToken,
          shown:
              !_released.contains(pending.name) ||
              pending.alreadyHas(result.id, held: result.held),
        ),
      );
      if (pending != null) await quietly(() => _drain.wakeHeld(pending));
      _drain.reachedWatched(pending?.endpoint ?? endpoint);
      return DeliveryOutcome.sent(result);
    } on UploadException catch (e) {
      if (epoch != _drain.epoch) {
        if (pending != null) _drain.discardedClaimed.remove(pending.name);
        await quietly(() async => pending?.remove());
        return DeliveryOutcome.failed(e.failure, saved: false);
      }
      if (e.retryable && pending != null) {
        await quietly(() => _drain.failed(pending, e));
        if (e.waitsForPlan) {
          _drain.plan.active = true;
          await quietly(() => _drain.plan.holdOthers(pending));
        }
        return DeliveryOutcome.failed(e.failure, saved: true);
      }
      await quietly(() async => pending?.remove());
      return DeliveryOutcome.failed(e.failure, saved: false);
    }
  }

  /// The capture flow closed: its report, if still waiting, now belongs to
  /// the drain. One that is being sent goes to it when the upload ends.
  void release(PendingReport? pending) {
    if (pending != null && _sending.contains(pending.name)) {
      _released.add(pending.name);
    } else {
      _drain.release(pending);
    }
  }

  /// The tester saw (copied, shared or closed) the link of [result].
  Future<void> seen(UploadResult result, {bool dismiss = false}) =>
      _drain.seen(result, dismiss: dismiss);

  Future<UploadResult> _sendWithQuickRetries(
    SealedReport sealed,
    String appKey,
    String endpoint,
    UploadGoing? going,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final started = _clock();
      try {
        return await uploadReport(
          client: client,
          endpoint: endpoint,
          appKey: appKey,
          sealed: sealed,
          keepKeyOnDevice: keepKeyOnDevice,
          clock: _clock,
          onTook: going?.took,
        );
      } on UploadException catch (e) {
        going?.restart();
        final fast = _clock().difference(started) < const Duration(seconds: 10);
        final again =
            e.retryable &&
            !e.waitsForPlan &&
            e.failure != UploadFailure.rateLimited &&
            fast &&
            attempt < quickRetries.length;
        if (!again) rethrow;
        // With jitter, so a whole team that lost the same network does not
        // retry at the same instant.
        await _sleep(withJitter(quickRetries[attempt], _random));
      }
    }
  }

  Future<ReportOutbox?> _outboxOnce() => _outbox ??= () async {
    final dir = await _storageDir();
    return dir == null ? null : ReportOutbox(dir, clock: _clock);
  }();
}

/// The app's private folder that is never purged and never backed up
/// (`ios/` and `android/` of this package), or, where the native side is
/// missing (desktop, tests), the user's application support folder. Never
/// the shared temporary folder: reports and their keys wait there.
Future<Directory?> defaultStorageDir() async {
  try {
    final path = await nativeApi.storageDir();
    if (path != null) return Directory(path);
  } on PlatformException {
    // Desktop, tests or a native side that refuses: falls through to the
    // application support folder.
  } on MissingPluginException {
    // Same.
  }
  try {
    return desktopStorageDir(Platform.environment, Platform.operatingSystem);
  } on Object {
    return null;
  }
}

/// The per-user application support folder of a desktop system, from its
/// environment, or null when there is none (the reports then wait only in
/// memory). Public for tests.
Directory? desktopStorageDir(Map<String, String> env, String os) {
  String? set(String key) {
    final value = env[key];
    return value == null || value.isEmpty ? null : value;
  }

  final String? base;
  switch (os) {
    case 'macos':
      final home = set('HOME');
      base = home == null ? null : '$home/Library/Application Support';
    case 'windows':
      base = set('LOCALAPPDATA') ?? set('APPDATA');
    default:
      final home = set('HOME');
      base =
          set('XDG_DATA_HOME') ?? (home == null ? null : '$home/.local/share');
  }
  return base == null ? null : Directory('$base/nabrila-outbox');
}
