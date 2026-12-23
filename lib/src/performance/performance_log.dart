import 'dart:collection';
import 'dart:math' as math;

import '../phone_class.dart';
import 'frame_judge.dart';
import 'performance_rules.dart';
import 'screen_visit.dart';

/// A moment the app stopped answering, in microseconds.
class Stall {
  Stall(this.from, this.to, this.lost, this.frame);

  int from;
  int to;

  /// How long the screen, or the app's thread, stood still.
  int lost;

  /// The picture that waited; null when nothing was being drawn.
  JudgedFrame? frame;

  SlowPart get part => frame?.part ?? SlowPart.busy;
}

/// How the phone was doing at one moment.
class PhoneSample {
  const PhoneSample({
    required this.at,
    this.cpuMicros,
    this.memoryBytes,
    this.heat = 0,
    this.powerSave = false,
    this.lowMemory = false,
  });

  final int at;

  /// Processor time the app has used since it started, all threads together.
  final int? cpuMicros;
  final int? memoryBytes;

  /// 0 nominal, 1 fair, 2 serious, 3 critical.
  final int heat;
  final bool powerSave;
  final bool lowMemory;
}

/// What the report and the light of the phone know about how the app runs:
/// every screen the person was on, every late picture, every time it froze
/// and every answer to a tap. Numbers only, never what is on the screen, and
/// only the newest of each. Pure: the meter feeds it.
///
/// Times in microseconds of the engine's clock.
class PerformanceLog {
  final Queue<ScreenVisit> _visits = ListQueue();
  final Queue<({int at, int lost})> _late = ListQueue();
  final Queue<Stall> _stalls = ListQueue();
  final Queue<({int at, int micros})> _taps = ListQueue();
  final Queue<Request> _requests = ListQueue();
  final Queue<PhoneSample> _phone = ListQueue();

  /// Work of the SDK that a picture may have waited for.
  final Queue<OwnWork> own = ListQueue();
  int _ownUi = 0;
  int _ownLost = 0;

  /// From the icon to the first picture of the app.
  int? startMicros;

  /// How strong the phone is; null when nobody says.
  PhoneClass? phoneClass;

  Iterable<ScreenVisit> get visits => _visits;
  Iterable<Stall> get stalls => _stalls;
  Iterable<({int at, int lost})> get late => _late;
  Iterable<({int at, int micros})> get taps => _taps;
  Iterable<Request> get requests => _requests;
  Iterable<PhoneSample> get phone => _phone;
  ScreenVisit? get current => _visits.isEmpty ? null : _visits.last;
  int get ownUiMicros => _ownUi;
  int get ownLostMicros => _ownLost;

  static const int _tooClose = 1000000;

  /// Share of one core the app used between the last two samples, as a
  /// percentage; null without both.
  int? get cpu => _phone.length < 2
      ? null
      : cpuBetween(_phone.elementAt(_phone.length - 2), _phone.last);

  static int? cpuBetween(PhoneSample before, PhoneSample after) {
    final from = before.cpuMicros;
    final to = after.cpuMicros;
    final wall = after.at - before.at;
    if (from == null || to == null || wall <= 0) return null;
    return ((to - from) * 100 / wall).round();
  }

  static const int _stall = PerformanceRules.stallMs * 1000;

  /// The app changed to [route] at [at]; [firstFrame] is the number of the
  /// first picture that shows it, and [painted] whether it already is.
  void screen(
    String? route, {
    required int at,
    required int firstFrame,
    bool painted = false,
  }) {
    // The engine tells of a picture up to a second after it is out, so the
    // name of the first screen may come before any of its pictures: all of
    // them are its own, and the first one is the start of the app.
    final opening = !_named && painted && _visits.isEmpty;
    if (_isNameOfFirst(route, at)) return;
    current?.left = at;
    final tap = _lastTap;
    _keep(
      _visits,
      ScreenVisit(
        route: route,
        at: at,
        asked: tap != null && at - tap <= _tapReach ? tap : at,
        firstFrame: opening ? 0 : firstFrame,
        painted: painted,
      ),
      30,
    );
    // One tap opens one screen.
    _lastTap = null;
  }

  bool _named = false;

  /// The SDK looks for the name of the first screen after the app has shown
  /// it, never before. What was painted meanwhile is that screen, and not
  /// another one without a name.
  bool _isNameOfFirst(String? route, int at) {
    if (_named || route == null) return false;
    _named = true;
    final first = current;
    final opened = first?.opened;
    if (first == null || first.route != null || opened == null) return false;
    if (at - opened > _nameReach) return false;
    first.route = route;
    return true;
  }

  /// What the app shows for longer than this without a name is something of
  /// its own, before its first screen.
  static const int _nameReach = 1000000;

  /// A finger came down at [at].
  void touched(int at) => current?.touched ??= at;

  int? _lastTap;

  /// A screen that opens this soon after a tap was asked for by it.
  static const int _tapReach = 3000000;

  void tapped(int at) => _lastTap = at;

  /// A tap at [at] was answered with a picture [micros] later.
  void answered(int at, int micros) {
    _keep(_taps, (at: at, micros: micros), 100);
    final visit = _visitAt(at);
    if (visit == null) return;
    visit.taps++;
    visit.slowestTap = math.max(visit.slowestTap, micros);
  }

  void request(Request request) => _keep(_requests, request, 60);

  /// The meter and the replay may ask the phone at the same time. The newest
  /// takes the place of the other: between two that close, the clocks of the
  /// phone count too little time to share the processor by.
  void sample(PhoneSample sample) {
    if (_phone.isNotEmpty && sample.at - _phone.last.at < _tooClose) {
      _phone.removeLast();
    }
    _keep(_phone, sample, 40);
    if (sample.memoryBytes != null) current?.memoryBytes = sample.memoryBytes;
  }

  void ownWork(OwnWork work) {
    _keep(own, work, 12);
    _ownUi += work.uiEnd - work.start;
  }

  void frame(JudgedFrame frame) {
    _ownLost += frame.own;
    if (frame.ours && frame.lost == 0) return;
    if (_visits.isEmpty) screen(null, at: frame.from, firstFrame: 0);
    final visit = _visitOf(frame.number);
    if (visit != null) {
      final opens = visit.opened == null;
      visit.add(frame);
      // The one before was on view until this one came.
      if (opens) _before(visit)?.left = visit.at;
    }
    if (frame.lost == 0) return;
    _keep(_late, (at: frame.from, lost: frame.lost), 300);
    if (frame.lost < _stall) return;
    _addStall(Stall(frame.from, frame.shown, frame.lost, frame));
  }

  /// When something held the app's thread, to tell why a picture waited: the
  /// engine says how long it took up to a second later.
  final Queue<Busy> busy = ListQueue();

  /// The app's thread did nothing but one thing from [from] to [to].
  void blocked(int from, int to) {
    // Under a refresh of the fastest screens nobody waits.
    if (to - from < 8000) return;
    _keep(busy, (start: from, end: to), 40);
    if (to - from >= _stall) _addStall(Stall(from, to, to - from, null));
  }

  /// The same freeze may be seen twice, by the pictures and by the thread.
  void _addStall(Stall stall) {
    for (final seen in _stalls.toList().reversed.take(8)) {
      final shared =
          math.min(seen.to, stall.to) - math.max(seen.from, stall.from);
      if (shared * 2 < math.min(seen.to - seen.from, stall.to - stall.from)) {
        continue;
      }
      seen
        ..from = math.min(seen.from, stall.from)
        ..to = math.max(seen.to, stall.to)
        ..lost = math.max(seen.lost, stall.lost)
        ..frame ??= stall.frame;
      return;
    }
    _keep(_stalls, stall, 40);
  }

  ScreenVisit? _visitOf(int frame) {
    for (final visit in _visits.toList().reversed) {
      if (visit.firstFrame <= frame) return visit;
    }
    return null;
  }

  ScreenVisit? _before(ScreenVisit visit) {
    ScreenVisit? before;
    for (final other in _visits) {
      if (identical(other, visit)) return before;
      before = other;
    }
    return null;
  }

  ScreenVisit? _visitAt(int at) {
    for (final visit in _visits.toList().reversed) {
      if (visit.at <= at) return visit;
    }
    return null;
  }

  void clear() {
    for (final list in [_visits, _late, _stalls, _taps, _requests, _phone]) {
      list.clear();
    }
    own.clear();
    busy.clear();
    _ownUi = 0;
    _ownLost = 0;
    _lastTap = null;
    startMicros = null;
  }

  static void _keep<T>(Queue<T> queue, T item, int most) {
    queue.addLast(item);
    while (queue.length > most) {
      queue.removeFirst();
    }
  }
}
