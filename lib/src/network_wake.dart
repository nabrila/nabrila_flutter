import 'dart:math';

import 'jitter.dart';
import 'report_types.dart';

/// Reports that wait only because the network failed. Their backoff grows up
/// to an hour, so when the app is opened, or when another report reaches the
/// same server, they are tried before their time. A wait the server asked for
/// is never cut short. The TypeScript core has the same rules in
/// `network-wake.ts`.
class NetworkWake {
  NetworkWake(this._clock, this._random);

  /// After a failed attempt, no report goes out before its time for this long
  /// (plus or minus 20 %), however many times the app is opened: without a
  /// network each try costs battery and maybe the whole upload. After a
  /// refusal of the server it is up to three times longer, at random: a whole
  /// team whose Wi-Fi just came back is over the limit of its key, and must
  /// not come back together again.
  static const Duration floor = Duration(minutes: 5);

  /// What a key may send per minute (`UPLOAD_LIMITER` in `cloudflare.config.ts`);
  /// the rest is refused.
  static const int _burstLimit = 10;
  static const Duration _burstWindow = Duration(minutes: 1);

  final DateTime Function() _clock;
  final Random _random;

  /// The app was opened and the reports were not tried yet: the floor may
  /// still hold them.
  bool _wanted = false;

  /// Some saved report waits for the network; assumed until a pass looked.
  bool _delayed = true;

  /// This pass tries them all, whatever their server.
  bool _all = false;

  /// Servers that took a report: in this pass, and for the next one.
  Set<String> _reached = {};
  Set<String> _reachedNext = {};

  /// Servers that failed in this pass.
  final Set<String> _refused = {};

  /// Reports whose early try failed: they go last, so one that never fits
  /// does not block the rest.
  final Set<String> _lost = {};

  /// Servers that said in this pass that they take reports ([askForRoom]).
  final Set<String> _roomy = {};

  /// Servers whose key went over its limit: every pass asks them first,
  /// until nothing waits.
  final Set<String> _busy = {};

  /// Requests of this phone since [_burstFrom].
  int _burst = 0;
  DateTime? _burstFrom;
  DateTime? _floorFrom;
  Duration _floorWait = Duration.zero;

  /// The app started or came back to the foreground.
  void request() => _wanted = true;

  /// Starts a pass over [reports] and returns the order to try them in.
  List<PendingReport> begin(List<PendingReport> reports) {
    final delayed = reports.where((p) => !p.sent && p.waitsForNetwork);
    _delayed = delayed.isNotEmpty;
    _all = _wanted && _delayed && floorLeft == Duration.zero;
    if (_all || !_delayed) _wanted = false;
    _reached = _reachedNext;
    _reachedNext = {};
    _refused.clear();
    _roomy.clear();
    if (reports.every((p) => p.sent)) _busy.clear();
    if (delayed.every((p) => _lost.contains(p.name))) _lost.clear();
    if (_lost.isEmpty || (!_all && _reached.isEmpty)) return reports;
    return [
      ...reports.where((p) => !_lost.contains(p.name)),
      ...reports.where((p) => _lost.contains(p.name)),
    ];
  }

  /// Whether [pending], which is not due yet, is tried now.
  bool allows(PendingReport pending) =>
      pending.mayGoEarly(_clock()) &&
      !_refused.contains(pending.endpoint) &&
      (_all || _reached.contains(pending.endpoint)) &&
      !_burstSpent();

  /// Whether to ask [endpoint] for room before a report goes there: once per
  /// pass, so that without a network, or with the key over its limit, the
  /// try costs one byte and not a whole report.
  bool mustAsk(String endpoint, {required bool early}) {
    if (_reached.contains(endpoint) || _roomy.contains(endpoint)) return false;
    return early || _busy.contains(endpoint);
  }

  /// [endpoint] takes reports now.
  void hasRoom(String endpoint) => _roomy.add(endpoint);

  /// A question or a report goes out: both count for the limit of the key.
  void count() {
    if (_burstLeft == Duration.zero) {
      _burstFrom = _clock();
      _burst = 0;
    }
    _burst++;
  }

  /// Whether this phone alone used up the minute of the key: what is left
  /// goes in the next one.
  bool _burstSpent() {
    final left = _burstLeft;
    if (_burst < _burstLimit || left == Duration.zero) return false;
    _wanted = true;
    _hold(left);
    return true;
  }

  Duration get _burstLeft => _left(_burstFrom, _burstWindow);

  /// A report reached [endpoint] in this pass. True when another pass has to
  /// send the ones skipped.
  bool reachedInPass(String endpoint) {
    if (!_delayed || _all || _reached.contains(endpoint)) return false;
    _reached.add(endpoint);
    _reachedNext.add(endpoint);
    return true;
  }

  /// A report reached [endpoint] while the tester watched. True when others
  /// may be waiting for it.
  bool reachedWatched(String endpoint) {
    count();
    if (_delayed) _reachedNext.add(endpoint);
    return _delayed;
  }

  /// An attempt failed: nothing else goes early to that server in this pass,
  /// nor anywhere for a while. [limited]: its key is over the limit, so the
  /// rest is tried again when the floor ends.
  void failed(
    PendingReport pending,
    Duration? retryAfter, {
    bool early = false,
    bool limited = false,
  }) {
    _delayed = true;
    if (limited) {
      _busy.add(pending.endpoint);
      _wanted = true;
    } else {
      // Whatever answered the question may let a report through: the next one
      // goes at its time.
      _busy.remove(pending.endpoint);
    }
    _roomy.remove(pending.endpoint);
    _refused.add(pending.endpoint);
    _reached.remove(pending.endpoint);
    _reachedNext.remove(pending.endpoint);
    if (early) _lost.add(pending.name);
    final spread = retryAfter == null ? 1 : 1 + 2 * _random.nextDouble();
    var wait = withJitter(floor * spread, _random);
    if (retryAfter != null && retryAfter > wait) wait = retryAfter;
    _hold(wait);
  }

  void _hold(Duration wait) {
    final left = floorLeft;
    _floorWait = left > wait ? left : wait;
    _floorFrom = _clock();
  }

  /// Time until the reports asked for with [request] may be tried; null when
  /// nobody asked.
  Duration? get wait => _wanted ? floorLeft : null;

  /// What is left of the floor.
  Duration get floorLeft => _left(_floorFrom, _floorWait);

  /// What is left of [wait] since [from]. A clock set back ends it instead of
  /// stretching it.
  Duration _left(DateTime? from, Duration wait) {
    if (from == null) return Duration.zero;
    final passed = _clock().difference(from);
    if (passed.isNegative || passed >= wait) return Duration.zero;
    return wait - passed;
  }
}
