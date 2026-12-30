import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'early_link.dart';
import 'jitter.dart';

// The plain types a report goes through, from sealing to the tester seeing
// its link. They touch neither the network nor the disk: `uploader.dart`
// and `outbox.dart` do that and hand these back.

/// Why an upload failed. The UI maps each one to a message for the tester.
enum UploadFailure {
  invalidKey,
  suspended,
  tooLarge,
  quota,
  planLimit,
  rateLimited,
  badEnvelope,
  network,
  server,
}

class UploadResult {
  UploadResult({
    required this.id,
    required this.link,
    required this.expiresAt,
    required this.keyStoredOnServer,
    required this.keyCustodyFailed,
    this.keyToken,
    this.held = false,
    this.linkChanged = false,
  });

  final String id;
  final bool held;

  /// The tester got another link while the report was being sent, and it does
  /// not open: this one replaces it.
  final bool linkChanged;

  /// `https://nabrila.com/r/<id>#k=<key>`. The key never reaches the server
  /// on the free plan.
  final String link;
  final String? expiresAt;

  /// True when the plan keeps the key (`keyCustody: "server"`) and it was stored.
  final bool keyStoredOnServer;

  /// True when the plan keeps the key but the second step failed. The link
  /// still opens the report.
  final bool keyCustodyFailed;

  /// The one-time permission the server gave this upload to store its key
  /// (`keyToken` of the `201`), kept for a later retry of the key.
  final String? keyToken;
}

/// Result of [sealReport]: the file to upload and the key that opens it.
class SealedReport {
  SealedReport({required this.envelope, required this.key});

  final Uint8List envelope;
  final Uint8List key;
}

/// Where a [PendingReport] keeps itself. The outbox implements it with
/// files; the report only decides what to keep and when.
abstract interface class PendingStore {
  /// Now, in UTC.
  DateTime now();

  /// The randomness of the waits' jitter.
  Random get random;

  /// The report as it was sealed, byte for byte.
  Future<SealedReport> load(PendingReport report);

  /// Writes the report's state down, one write at a time.
  Future<void> save(PendingReport report);

  /// Merges [shown] / [keyPending] against the latest on-disk state and
  /// deletes the report once settled.
  Future<void> update(
    PendingReport report, {
    bool? shown,
    bool? keyPending,
    bool? keyStoredOnServer,
  });

  /// Deletes the report.
  Future<void> remove(PendingReport report);

  /// Deletes only the encrypted envelope: the server has the report.
  Future<void> dropEnvelope(PendingReport report);
}

/// One sealed report waiting on the phone, with its retry state.
class PendingReport {
  PendingReport(
    this._store,
    this.name, {
    required this.key,
    required this.appKey,
    required this.endpoint,
    required this.createdAt,
    required this.nextAt,
  });

  /// Reads the state written by [toJson]; throws when it is broken.
  factory PendingReport.fromJson(
    PendingStore store,
    String name,
    Map<Object?, Object?> json,
  ) {
    final attempts = json['attempts'] as int;
    if (attempts < 0) {
      throw const FormatException('negative attempts');
    }
    // Unreadable: the reason of the wait is not known, so it is not cut short.
    final asked = json['askedUntil'];
    final askedUntil = asked is String ? DateTime.tryParse(asked) : null;
    return PendingReport(
        store,
        name,
        key: base64Decode(json['key'] as String),
        appKey: json['appKey'] as String,
        endpoint: json['endpoint'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        nextAt: DateTime.parse(json['nextAt'] as String),
      )
      ..attempts = attempts
      ..sentId = json['sentId'] as String?
      ..expiresAt = json['expiresAt'] as String?
      ..earlyId = json['earlyId'] is String ? json['earlyId'] as String : null
      ..held = json['held'] == true
      ..keyStoredOnServer = json['keyStoredOnServer'] == true
      ..keyPending = json['keyPending'] == true
      ..keyToken = json['keyToken'] is String
          ? json['keyToken'] as String
          : null
      ..shown = json['shown'] == true
      ..waitsForPlan = json['waitsForPlan'] == true
      ..waitsForNetwork =
          json['waitsForNetwork'] == true &&
          (asked == null || askedUntil != null)
      ..askedUntil = askedUntil;
  }

  final PendingStore _store;
  final String name;
  final Uint8List key;

  final String appKey;
  final String endpoint;
  final DateTime createdAt;

  /// Failed attempts so far.
  int attempts = 0;

  /// Earliest time of the next automatic attempt.
  DateTime nextAt;

  /// Set once the server made the report.
  String? sentId;
  String? expiresAt;

  /// The plan keeps the key and the server does not have it yet.
  bool keyPending = false;
  bool keyStoredOnServer = false;
  bool held = false;

  /// The server's permission to store the key of this report, for the
  /// retries of [keyPending].
  String? keyToken;

  /// The tester already saw the link.
  bool shown = false;

  /// The `id` of the link the tester already has, given while the report was
  /// still being sent (D57). Null when they have none.
  String? earlyId;

  /// Whether the link the tester already has opens the report made as [id]:
  /// there is nothing new to show them.
  bool alreadyHas(String id, {required bool held}) => earlyId == id && !held;

  /// Writes down which link the tester has; throws when the disk refuses.
  Future<void> keepEarlyId(String? id) {
    earlyId = id;
    return _save();
  }

  /// The team's plan refused it (month used up, app paused): it waits for
  /// the plan, up to [ReportOutbox.maxPlanAge], instead of backing off.
  bool waitsForPlan = false;

  /// It waits only because the network failed: nobody asked for this wait, so
  /// it may be cut short (`NetworkWake`). False for an entry saved by an
  /// older SDK, whose reason is not known.
  bool waitsForNetwork = false;

  /// Until when the server last asked to wait (`Retry-After`): never tried
  /// early before then.
  DateTime? askedUntil;

  bool get sent => sentId != null;

  /// Nothing left to do: the link was seen and the key, if needed, stored.
  bool get settled => sent && shown && !keyPending;

  /// The report as it was sealed, byte for byte.
  Future<SealedReport> load() => _store.load(this);

  /// The longest wait between two attempts.
  static const Duration maxWait = Duration(hours: 1);

  /// The longest wait of a report that [waitsForPlan], even when the month
  /// resets later: a team that upgrades mid-month gets the report within a
  /// day of the app being open. Each try sends the whole report again, so
  /// it is not more often.
  static const Duration maxPlanWait = Duration(days: 1);

  /// Up to this much is added to a wait for the plan, so the phones of a
  /// whole team do not all come back at 00:00 UTC on the 1st.
  static const Duration planSpread = Duration(minutes: 30);

  /// Whether an automatic attempt is due at [now]. A wait longer than the
  /// longest backoff means the clock went back: it is due.
  bool dueAt(DateTime now) {
    final wait = nextAt.difference(now.toUtc());
    final longest = waitsForPlan ? maxPlanWait + planSpread : maxWait;
    return wait <= Duration.zero || wait > longest * 1.25;
  }

  /// Whether this report, not due yet, may be tried at [now]: only the
  /// network delays it, and any wait the server asked for has passed.
  bool mayGoEarly(DateTime now) {
    final asked = askedUntil;
    return waitsForNetwork && (asked == null || !now.isBefore(asked));
  }

  /// Records a failed attempt and waits longer before the next one: 30 s,
  /// 1, 2, 4, 8 minutes and so on, up to an hour, with some jitter so many
  /// phones that lost the same network do not all come back at once. The
  /// server's `Retry-After`, when longer, wins.
  ///
  /// With [waitsForPlan] the plan refused it: it waits what the server asked
  /// (the reset of the month), a day at most, plus a spread, and lives up to
  /// [ReportOutbox.maxPlanAge] from then on.
  ///
  /// [network] says that nothing answered. An [early] attempt, made before
  /// its time, does not count: the report keeps the wait it had, unless the
  /// server asked for a longer one.
  Future<void> failed({
    Duration? retryAfter,
    bool waitsForPlan = false,
    bool network = false,
    bool early = false,
  }) async {
    if (retryAfter != null && !waitsForPlan) {
      askedUntil = _store.now().add(retryAfter);
    }
    if (early && !waitsForPlan) {
      if (retryAfter == null) return;
      if (askedUntil!.isAfter(nextAt)) nextAt = askedUntil!;
      return _save();
    }
    attempts++;
    this.waitsForPlan = waitsForPlan;
    waitsForNetwork = network;
    if (waitsForPlan) {
      var wait = retryAfter ?? maxPlanWait;
      if (wait.isNegative) wait = Duration.zero;
      if (wait > maxPlanWait) wait = maxPlanWait;
      final spread = planSpread.inMilliseconds * _store.random.nextDouble();
      nextAt = _store.now().add(wait + Duration(milliseconds: spread.round()));
      return _save();
    }
    final shift = max(0, min(attempts - 1, 7));
    final base = Duration(seconds: 30 * (1 << shift));
    final capped = base > maxWait ? maxWait : base;
    var wait = withJitter(capped, _store.random);
    if (retryAfter != null && retryAfter > wait) wait = retryAfter;
    nextAt = _store.now().add(wait);
    await _save();
  }

  /// Another report for the same app was just held by the plan: this one
  /// would be refused the same way, so it waits as long instead of sending
  /// its bytes for nothing.
  Future<void> waitLike(PendingReport held) async {
    waitsForPlan = true;
    waitsForNetwork = false;
    if (held.nextAt.isAfter(nextAt)) nextAt = held.nextAt;
    await _save();
  }

  /// The plan lets reports in again (another one for the same app just went
  /// out): this one is due now instead of at its next daily try.
  Future<void> retryNow() async {
    nextAt = _store.now();
    await _save();
  }

  /// Whether this report goes to the same app on the same server as [other].
  bool sameDestination(PendingReport other) =>
      appKey == other.appKey && endpoint == other.endpoint;

  /// The server made the report. The envelope is no longer needed; the
  /// state stays until [settled].
  Future<void> markSent({
    required String id,
    String? expiresAt,
    required bool keyPending,
    bool held = false,
    bool keyStoredOnServer = false,
    required bool shown,
    String? keyToken,
  }) async {
    sentId = id;
    waitsForPlan = false;
    waitsForNetwork = false;
    askedUntil = null;
    this.held = held;
    this.keyStoredOnServer = keyStoredOnServer;
    this.expiresAt = expiresAt;
    this.keyPending = keyPending;
    this.keyToken = keyPending ? keyToken : null;
    this.shown = shown;
    attempts = 0;
    nextAt = _store.now();
    if (settled) return remove();
    await _save();
    await _store.dropEnvelope(this);
  }

  /// Saves [shown] and [keyPending] against the latest on-disk state, and
  /// deletes the entry once settled.
  Future<void> update({
    bool? shown,
    bool? keyPending,
    bool? keyStoredOnServer,
  }) => _store.update(
    this,
    shown: shown,
    keyPending: keyPending,
    keyStoredOnServer: keyStoredOnServer,
  );

  /// Deletes the report.
  Future<void> remove() => _store.remove(this);

  Future<void> _save() => _store.save(this);

  Map<String, Object?> toJson() => {
    'v': 1,
    'key': base64Encode(key),
    'appKey': appKey,
    'endpoint': endpoint,
    'createdAt': createdAt.toIso8601String(),
    'attempts': attempts,
    'nextAt': nextAt.toIso8601String(),
    'sentId': sentId,
    'expiresAt': expiresAt,
    if (earlyId != null) 'earlyId': earlyId,
    if (held) 'held': true,
    if (keyStoredOnServer) 'keyStoredOnServer': true,
    'keyPending': keyPending,
    'keyToken': keyToken,
    'shown': shown,
    if (waitsForPlan) 'waitsForPlan': true,
    if (waitsForNetwork) 'waitsForNetwork': true,
    if (askedUntil != null) 'askedUntil': askedUntil!.toIso8601String(),
  };
}

/// What happened to a report the tester just sent.
class DeliveryOutcome {
  const DeliveryOutcome.sent(UploadResult this.result)
    : failure = null,
      saved = false;
  const DeliveryOutcome.failed(
    UploadFailure this.failure, {
    required this.saved,
  }) : result = null;

  final UploadResult? result;
  final UploadFailure? failure;

  /// True when the report stayed on the phone and goes out on its own as
  /// soon as it can.
  final bool saved;
}

/// A report the tester is sending: sealed once and kept on disk once, however
/// many times the send is tried again (`ReportDelivery.send`).
class ReportShipment {
  SealedReport? sealed;
  PendingReport? pending;

  /// The link shown while the report was still being sent, if it was.
  EarlyLink? early;

  /// The capture flow is gone.
  bool closed = false;

  /// Forgets the sealed report: the next send makes another one.
  void unseal() {
    sealed = null;
    early = null;
  }
}
