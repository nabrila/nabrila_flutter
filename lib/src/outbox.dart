import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'report_types.dart';

export 'report_types.dart' show PendingReport;

/// Sealed reports wait here, on the phone's disk, until the server confirms
/// them (D28). A report is written before its first upload attempt, so a
/// lost connection, a timeout or the app being closed never loses it; the
/// next attempt sends the very same bytes, and the server answers a repeat
/// with the report it already made.
///
/// Each report is two files: `<name>.nbr` (the encrypted envelope) and
/// `<name>.json` (its key, where it goes and its retry state). Both stay in
/// the app's private storage. Once sent, the envelope is deleted and the
/// state stays only until the tester has seen the link (and the team plan
/// has the key), so a link is never lost to the app closing at the wrong
/// moment.
class ReportOutbox implements PendingStore {
  ReportOutbox(
    this.dir, {
    DateTime Function()? clock,
    Random? random,
    this.maxBytes = defaultMaxBytes,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  final Directory dir;
  final DateTime Function() _clock;
  final Random _random;

  @override
  Random get random => _random;

  /// The most the envelopes waiting may weigh together; the oldest go first.
  final int maxBytes;

  /// Reports older than this are dropped: the tester has long moved on.
  static const Duration maxAge = Duration(days: 7);

  /// A report the team's plan holds back ([PendingReport.waitsForPlan])
  /// lives longer: a month used up on the 2nd resets 29 days later, and the
  /// app may not be opened again until a few days after the 1st. Past this,
  /// a paused app that nobody picked again is not coming back for it.
  static const Duration maxPlanAge = Duration(days: 35);

  /// At most this many reports wait; the oldest go first.
  static const int maxReports = 10;

  /// The most the waiting envelopes may weigh together: 10 MiB. One envelope
  /// is at most 2 MiB and a report with its video is a few hundred KB, so
  /// 10 reports of the cap by count could take 20 MiB of a phone with no
  /// room; 10 MiB still holds 5 reports of the largest size, or all 10 of
  /// the usual one. The newest report is never dropped for it.
  static const int defaultMaxBytes = 10 * 1024 * 1024;

  /// Every write and listing runs one at a time: a listing must never see
  /// a report halfway written and take it for a broken one, nor sweep the
  /// temporary file of a write in progress.
  Future<void> _last = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final run = _last.then((_) => work());
    _last = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  @override
  DateTime now() => _clock().toUtc();

  File _envelopeFile(String name) => File('${dir.path}/$name.nbr');
  File _stateFile(String name) => File('${dir.path}/$name.json');

  @override
  Future<SealedReport> load(PendingReport report) async => SealedReport(
    envelope: await _envelopeFile(report.name).readAsBytes(),
    key: report.key,
  );

  @override
  Future<void> save(PendingReport report) => _serial(() async {
    if (!await _stateFile(report.name).exists()) return;
    await _write(report);
  });

  @override
  Future<void> update(PendingReport report, {bool? shown, bool? keyPending}) =>
      _serial(() async {
        final latest = await _load(report.name);
        if (latest == null) return;
        report
          ..sentId = latest.sentId
          ..expiresAt = latest.expiresAt
          ..shown = latest.shown
          ..keyPending = latest.keyPending
          ..keyToken = latest.keyToken
          ..attempts = latest.attempts
          ..nextAt = latest.nextAt
          ..waitsForPlan = latest.waitsForPlan;
        if (shown != null) report.shown = shown;
        if (keyPending != null) report.keyPending = keyPending;
        if (!report.keyPending) report.keyToken = null;
        if (report.settled) return _deleteFiles(report.name);
        await _write(report);
      });

  @override
  Future<void> remove(PendingReport report) =>
      _serial(() => _deleteFiles(report.name));

  @override
  Future<void> dropEnvelope(PendingReport report) =>
      _deleteQuietly(_envelopeFile(report.name));

  Future<void> _write(PendingReport report) => _writeAtomic(
    _stateFile(report.name),
    utf8.encode(jsonEncode(report.toJson())),
  );

  Future<void> _deleteFiles(String name) async {
    await _deleteQuietly(_envelopeFile(name));
    await _deleteQuietly(_stateFile(name));
  }

  /// The entry called [name], or null when it is broken for good (missing
  /// state, bad JSON). Throws [FileSystemException] when it cannot be read
  /// right now.
  Future<PendingReport?> _load(String name) async {
    final state = _stateFile(name);
    if (!await state.exists()) return null;
    final bytes = await state.readAsBytes();
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map;
      // Not sent yet and no envelope: nothing to send.
      if (json['sentId'] == null && !await _envelopeFile(name).exists()) {
        return null;
      }
      return PendingReport.fromJson(this, name, json);
    } on Object {
      return null;
    }
  }

  /// Keeps [sealed], bound for [appKey] at [endpoint], and returns its
  /// handle. A later build with another key or server still sends it where
  /// it was meant to go.
  Future<PendingReport> add(
    SealedReport sealed, {
    required String appKey,
    required String endpoint,
  }) => _serial(() async {
    await dir.create(recursive: true);
    final created = now();
    final name =
        '${created.microsecondsSinceEpoch}-${_random.nextInt(1 << 32).toRadixString(16)}';
    final report = PendingReport(
      this,
      name,
      key: sealed.key,
      appKey: appKey,
      endpoint: endpoint,
      createdAt: created,
      nextAt: created,
    );
    // Envelope first, then the state that points to it: a crash in between
    // leaves an envelope without state, which [pending] cleans up.
    await _writeAtomic(_envelopeFile(name), sealed.envelope);
    await _write(report);
    await _trim(report.name);
    return report;
  });

  /// Every report still waiting or still to be seen, oldest first. Broken
  /// or expired entries are deleted on the way.
  Future<List<PendingReport>> pending() => _serial(_pending);

  Future<List<PendingReport>> _pending() async {
    if (!await dir.exists()) return const [];
    final at = now();
    final out = <PendingReport>[];
    final names = <String>{};
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final file = entity.uri.pathSegments.last;
      if (file.endsWith('.tmp')) {
        await _deleteQuietly(entity);
        continue;
      }
      final dot = file.lastIndexOf('.');
      if (dot > 0) names.add(file.substring(0, dot));
    }
    for (final name in names) {
      final PendingReport? report;
      try {
        report = await _load(name);
      } on FileSystemException {
        // Locked (iOS before the first unlock) or busy: not broken. It is
        // left alone and read on a later pass.
        continue;
      }
      // A clock moved by days either way counts as old too: better than a
      // report that never expires.
      final life = report != null && report.waitsForPlan ? maxPlanAge : maxAge;
      if (report == null || at.difference(report.createdAt).abs() > life) {
        await _deleteFiles(name);
        continue;
      }
      out.add(report);
    }
    out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return out;
  }

  Future<void> _trim(String keepName) async {
    final all = await _pending();
    // Never evict the report just added, even if the system clock jumped backwards.
    final candidates = [
      for (final r in all)
        if (r.name != keepName) r,
    ];
    final extra = max(0, all.length - maxReports);
    final dropped = <String>{};
    for (final old in candidates.take(extra)) {
      await _deleteFiles(old.name);
      dropped.add(old.name);
    }
    // By weight too: only unsent reports hold an envelope; sent unseen links stay.
    final waiting = [
      for (final r in all)
        if (!dropped.contains(r.name) && !r.sent) r,
    ];
    final sizes = <PendingReport, int>{};
    var total = 0;
    for (final report in waiting) {
      final file = _envelopeFile(report.name);
      final size = await file.exists() ? await file.length() : 0;
      sizes[report] = size;
      total += size;
    }
    for (final old in waiting) {
      if (total <= maxBytes) break;
      if (old.name == keepName) continue;
      total -= sizes[old]!;
      await _deleteFiles(old.name);
    }
  }
}

/// Writes through a temporary file and a rename, so a crash never leaves a
/// half-written file under the real name.
Future<void> _writeAtomic(File file, List<int> bytes) async {
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsBytes(bytes, flush: true);
  await tmp.rename(file.path);
}

Future<void> _deleteQuietly(File file) async {
  try {
    await file.delete();
  } on FileSystemException {
    // Already gone.
  }
}
