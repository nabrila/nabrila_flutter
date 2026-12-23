import 'dart:math' as math;

import 'frame_judge.dart';

/// Movement and what of it was lost, in microseconds.
class Fluency {
  int moving = 0;
  int lost = 0;
  int worst = 0;

  /// What was [lost], by what took the longest in each late picture.
  final Map<SlowPart, int> lostIn = {};

  void add(JudgedFrame frame) {
    moving += frame.moving;
    if (frame.lost == 0) return;
    lost += frame.lost;
    worst = math.max(worst, frame.lost);
    lostIn[frame.part] = (lostIn[frame.part] ?? 0) + frame.lost;
  }

  /// Milliseconds lost in a second of movement.
  double get perSecond => moving == 0 ? 0 : lost * 1000 / moving;
}

/// A request of the app, in microseconds of the engine's clock.
class Request {
  Request(this.start, [this.end]);

  final int start;

  /// When its answer had arrived; null while it is on its way.
  int? end;
}

/// One time the person was on a screen. Times in microseconds of the
/// engine's clock.
class ScreenVisit {
  ScreenVisit({
    required this.route,
    required this.at,
    required this.asked,
    required this.firstFrame,
    this.painted = false,
  });

  /// Null while the SDK does not know its name: before the first screen, and
  /// after the session was cleared.
  String? route;

  /// When the app changed to it, and when the person asked for it: the tap
  /// before it, or the same instant without one.
  int at;
  int asked;

  /// Number of the first picture that shows it.
  final int firstFrame;

  /// The SDK heard of it with that picture already painted: the app had asked
  /// for it before it began.
  final bool painted;

  /// When the app left it; null while it is on view.
  int? left;

  /// When its first picture reached the screen.
  int? opened;

  /// It opened with the app: how long that took is the start of the app.
  bool withApp = false;

  /// When a finger first came down on it: from then on, what moves is also
  /// the person's doing.
  int? touched;

  int frames = 0;
  int late = 0;
  final Fluency all = Fluency();
  final Fluency scroll = Fluency();
  int? memoryBytes;

  /// Slowest answer to a tap on it, and how many were measured.
  int slowestTap = 0;
  int taps = 0;

  /// Stretches with a picture after another, to tell when it went still.
  final List<({int start, int end})> _painted = [];

  /// This long without a new picture is a screen at rest.
  static const int restMicros = 250000;

  void add(JudgedFrame frame) {
    if (opened == null) {
      opened = frame.shown;
      withApp = frame.first;
      if (painted) {
        at = math.min(at, frame.began);
        asked = math.min(asked, at);
      }
    }
    frames++;
    if (frame.lost > 0) late++;
    all.add(frame);
    if (frame.scrolling) scroll.add(frame);
    final last = _painted.isEmpty ? null : _painted.last;
    if (last != null && frame.from - last.end < restMicros) {
      _painted.last = (start: last.start, end: math.max(last.end, frame.shown));
    } else if (_painted.length < _mostStretches) {
      _painted.add((start: frame.from, end: frame.shown));
    }
  }

  static const int _mostStretches = 24;

  /// When it had everything on it: the first time it went still with no
  /// request left that it was waiting for. Null while that has not happened,
  /// also when something on it never stops moving.
  int? readyAt(Iterable<Request> requests, {required int now}) {
    if (opened == null || _painted.isEmpty) return null;
    var still = _endOf(_painted.first);
    for (var i = 0; i < _mostStretches; i++) {
      final awaited = requests
          .where((r) => r.start <= still + _nearMicros)
          .where((r) => r.start >= asked - _nearMicros);
      var pending = still;
      for (final request in awaited) {
        final end = request.end;
        // Nobody knows when it will have it all.
        if (end == null) return null;
        pending = math.max(pending, end);
      }
      if (pending == still) break;
      // What the last answer changed on the screen, if it changed anything.
      still = pending;
      for (final stretch in _painted) {
        if (stretch.end > pending && stretch.start <= pending + _nearMicros) {
          still = math.max(pending, _endOf(stretch));
          break;
        }
      }
    }
    return (left ?? now) - still >= restMicros ? still : null;
  }

  /// When the app was done with what it painted in [stretch]. A person who
  /// scrolls right away keeps it painting, and that is not the screen opening.
  int _endOf(({int start, int end}) stretch) {
    final touched = this.touched;
    if (touched == null || touched >= stretch.end) return stretch.end;
    return math.max(touched, math.max(stretch.start, opened!));
  }

  /// A request this close to a change belongs with it.
  static const int _nearMicros = 100000;
}
