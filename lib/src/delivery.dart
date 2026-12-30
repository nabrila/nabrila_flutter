import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'background.dart';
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
  Future<DeliveryOutcome> send(
    ReportShipment shipment,
    Future<SealedReport> Function() seal,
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
    final outcome = await deliver(sealed, shipment.pending);
    if (!outcome.saved) {
      release(shipment.pending);
      shipment.pending = null;
    }
    return outcome;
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
    PendingReport? pending,
  ) => runInBackground(() => _deliver(sealed, pending));

  Future<DeliveryOutcome> _deliver(
    SealedReport sealed,
    PendingReport? pending,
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
      // The tester sees the link now; only a key still to store keeps it.
      await quietly(
        () async => pending?.markSent(
          id: result.id,
          expiresAt: result.expiresAt,
          held: result.held,
          keyStoredOnServer: result.keyStoredOnServer,
          keyPending: result.keyCustodyFailed,
          keyToken: result.keyToken,
          shown: true,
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
  /// the drain.
  void release(PendingReport? pending) => _drain.release(pending);

  /// The tester saw (copied, shared or closed) the link of [result].
  Future<void> seen(UploadResult result, {bool dismiss = false}) =>
      _drain.seen(result, dismiss: dismiss);

  Future<UploadResult> _sendWithQuickRetries(
    SealedReport sealed,
    String appKey,
    String endpoint,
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
        );
      } on UploadException catch (e) {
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
