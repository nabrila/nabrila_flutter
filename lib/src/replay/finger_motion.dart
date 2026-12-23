import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'motion_series.dart';
import 'screen_place.dart';

/// One finger, from the moment it touches the screen until it leaves.
class FingerTrack {
  /// Half a point of the screen each way, about what a finger shakes. On the
  /// clock that stamps the touches.
  final MotionSeries path = MotionSeries(const [15, 8]);

  /// Our clock minus that one, in ms. The smallest of all its touches: one
  /// the app handled late, because it was busy, does not move the others.
  int? _gap;

  void _touch(int stamp, int now) =>
      _gap = math.min(_gap ?? now - stamp, now - stamp);

  int get endMs => path.endMs + _gap!;

  (Object?, int) pack(int zero) {
    final points = path.toJson(zero - _gap!);
    return (points, points.length);
  }
}

/// The way of every finger over the app. The phone stamps each touch, so one
/// handled late is still on time.
class FingerMotion {
  FingerMotion(this._clock);

  final DateTime Function() _clock;
  final Map<int, FingerTrack> _down = {};

  /// Oldest first.
  final List<FingerTrack> tracks = [];

  static const int _mostTracks = 400;
  static const int _mostAtOnce = 5;
  static const int _mostPoints = 600;

  bool follows(int pointer) => _down.containsKey(pointer);

  /// A finger went down at [local], in the pixels of a screen of [size].
  void down(PointerEvent event, Offset local, Size size) {
    if (_down.length >= _mostAtOnce) return;
    final finger = _down[event.pointer] = FingerTrack();
    tracks.add(finger);
    if (tracks.length > _mostTracks) tracks.removeAt(0);
    _add(finger, event, local, size);
  }

  void move(PointerEvent event, Offset local, Size size) {
    final finger = _down[event.pointer];
    if (finger == null || finger.path.length >= _mostPoints) return;
    _add(finger, event, local, size);
  }

  void up(PointerEvent event) {
    final finger = _down.remove(event.pointer);
    finger?._touch(event.timeStamp.inMilliseconds, _nowMs);
    finger?.path.close();
  }

  /// Nothing is kept of where [pointer] has been, nor of where it goes.
  void forget(int pointer) => tracks.remove(_down.remove(pointer));

  void rest() {
    for (final finger in _down.values) {
      finger.path.close();
    }
    _down.clear();
  }

  int get _nowMs => _clock().millisecondsSinceEpoch;

  void _add(FingerTrack finger, PointerEvent event, Offset local, Size size) {
    if (!local.isFinite) return;
    final stamp = event.timeStamp.inMilliseconds;
    finger._touch(stamp, _nowMs);
    finger.path.look(stamp, [
      unitsOf(local.dx, size.width),
      unitsOf(local.dy, size.height),
    ]);
  }
}
