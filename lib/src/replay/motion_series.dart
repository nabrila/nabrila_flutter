/// Values over time, kept with as few points as they need: a point goes away
/// while the straight line between its neighbours passes within [tolerance]
/// of it. A finger held still costs two points and a fling about twenty, and
/// whoever draws straight lines between the points gets the movement back.
///
/// The React Native SDK runs the same rule on both phones
/// (`MotionSeries.kt`, `MotionSeries.swift`): `test/fixtures/motion.json`
/// holds the cases the three must answer alike, number for number.
class MotionSeries {
  MotionSeries(this.tolerance)
    : _low = List.filled(tolerance.length, double.negativeInfinity),
      _high = List.filled(tolerance.length, double.infinity),
      _last = List.filled(tolerance.length + 1, 0);

  /// How far each value of a dropped point may be from the line, both ways.
  final List<int> tolerance;

  /// `[t, v0, v1, …]` of each point kept, one after the other.
  final List<int> _points = [];

  /// The slopes, per value, of the lines that start at the last point kept
  /// and pass close enough to every point seen after it.
  final List<double> _low;
  final List<double> _high;

  /// The newest point, not kept yet.
  final List<int> _last;
  bool _pending = false;

  int get _width => tolerance.length + 1;

  bool get isEmpty => _points.isEmpty;

  /// Points kept so far.
  int get length => _points.length ~/ _width;

  /// Whether every point kept has the values of the first one.
  bool get still {
    for (var at = _width; at < _points.length; at++) {
      if (at % _width != 0 && _points[at] != _points[at - _width]) return false;
    }
    return true;
  }

  /// Time of the first point and of the newest one, in ms.
  int get startMs => _points.first;
  int get endMs => _pending ? _last[0] : _points[_points.length - _width];

  /// The newest value number [i].
  int last(int i) =>
      _pending ? _last[i + 1] : _points[_points.length - _width + i + 1];

  /// Adds the [values] at [t] ms. A point that is not newer than the last one
  /// is ignored: time never goes back.
  void add(int t, List<int> values) {
    if (_points.isEmpty) return _keep(t, values);
    if (t <= endMs) return;
    var since = t - _points[_points.length - _width];
    if (_pending && !_fits(since, values)) {
      _keepLast();
      since = t - _points[_points.length - _width];
    }
    final from = _points.length - _width + 1;
    for (var i = 0; i < tolerance.length; i++) {
      final step = values[i] - _points[from + i];
      final low = (step - tolerance[i]) / since;
      final high = (step + tolerance[i]) / since;
      if (low > _low[i]) _low[i] = low;
      if (high < _high[i]) _high[i] = high;
      _last[i + 1] = values[i];
    }
    _last[0] = t;
    _pending = true;
  }

  /// Longest wait between two looks at something that is on the move: a few
  /// frames.
  static const int lookMs = 40;

  /// [add], for what is read as it is shown. With more than [lookMs] since
  /// the last time nothing new was shown, so it stood still until now: a
  /// finger that waits half way, or an app that freezes, is seen as it was
  /// and not as a slow drift.
  void look(int t, List<int> values) {
    if (_points.isNotEmpty && t - endMs > lookMs) {
      add(t - 1, [for (var i = 0; i < tolerance.length; i++) last(i)]);
    }
    add(t, values);
  }

  /// Keeps the newest point: nothing else is coming.
  void close() {
    if (_pending) _keepLast();
  }

  /// `[t, v0, …, Δt, Δv0, …]`: the first point, with its time counted from
  /// [originMs], and then what each one adds to the one before.
  List<int> toJson(int originMs) {
    final out = <int>[];
    final end = _points.length;
    for (var at = 0; at < end; at++) {
      if (at >= _width) {
        out.add(_points[at] - _points[at - _width]);
      } else {
        out.add(at == 0 ? _points[0] - originMs : _points[at]);
      }
    }
    return out;
  }

  bool _fits(int since, List<int> values) {
    final from = _points.length - _width + 1;
    for (var i = 0; i < tolerance.length; i++) {
      final slope = (values[i] - _points[from + i]) / since;
      if (slope < _low[i] || slope > _high[i]) return false;
    }
    return true;
  }

  void _keepLast() {
    _points.addAll(_last);
    _pending = false;
    _low.fillRange(0, _low.length, double.negativeInfinity);
    _high.fillRange(0, _high.length, double.infinity);
  }

  void _keep(int t, List<int> values) => _points
    ..add(t)
    ..addAll(values);
}
