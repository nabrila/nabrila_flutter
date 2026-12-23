import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'finger_motion.dart';
import 'list_motion.dart';
import 'motion_series.dart';
import 'phone_clock.dart';
import 'screen_motion.dart';

/// Measures how the app moves between two pictures of the replay: where the
/// finger goes, how far each list scrolls and how screens, sheets and dialogs
/// come and go. The viewer moves the real pictures along those measures, so
/// the replay flows at the speed of the screen while the phone takes one or
/// two pictures a second.
///
/// It only does something while something moves: a few numbers read after a
/// frame that was painted anyway. It keeps positions, never content nor
/// anything of the app itself, and nothing at all of a finger that touches a
/// `NabrilaMask` or lands on a text field, nor of a list inside one: the
/// spots on a PIN pad spell the PIN, and so does a wheel.
class ReplayMotion {
  ReplayMotion({required this._clock, required this._root});

  final DateTime Function() _clock;

  /// The box the pictures are taken from; everything is measured inside it.
  /// Null while nobody records, and then nothing is measured.
  final RenderBox? Function() _root;

  late final FingerMotion _fingers = FingerMotion(_clock);
  final ListMotion _lists = ListMotion();
  final ScreenMotion _screens = ScreenMotion();
  late final PhoneClock _frames = PhoneClock(_clock);
  int _frameMs = 0;
  int _picturedMs = 0;

  /// Numbers a report may carry; the oldest movements go first.
  static const int maxNumbers = 12000;

  /// The routes on view, for the back gesture.
  set tops(Iterable<Route<dynamic>> Function() value) => _screens.tops = value;

  /// True while a screen, a sheet or a dialog is coming or going. A picture
  /// taken now would show two screens half way.
  bool get screenMoving => _screens.moving(_nowMs);

  bool get scrolling => _lists.running;

  /// How much of its own box the most scrolled list moved since the last
  /// picture: past one, content went by that no picture has.
  double get travelled => _lists.travelled;

  /// When the frame being shown was made: the instant of the newest offsets.
  DateTime get frameAt => DateTime.fromMillisecondsSinceEpoch(_frameMs);

  /// A picture was just taken, that says it is of [at]: distances count from
  /// here.
  void pictured(DateTime at) {
    _picturedMs = at.millisecondsSinceEpoch;
    _lists.pictured();
  }

  /// Whether the way of this finger is being kept.
  bool follows(int pointer) => _fingers.follows(pointer);

  /// A finger went down at [local], outside any mask and any text field.
  void touchDown(PointerEvent event, Offset local) {
    if (_box case final root?) _fingers.down(event, local, root.size);
  }

  void touchMove(PointerEvent event, Offset local) {
    if (_box case final root?) _fingers.move(event, local, root.size);
  }

  void touchUp(PointerEvent event) => _fingers.up(event);

  /// The finger got to a mask: nothing is kept of it, not even its way there.
  void touchForget(int pointer) => _fingers.forget(pointer);

  /// What every scrollable of the app says on its way up. Never stops it.
  void onScroll(ScrollNotification notification) {
    // A list that is laid out shorter while it flies tells that it stopped
    // before anything can be measured. [onFrame] sees it.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      return;
    }
    if (_box case final root?) {
      _lists.onScroll(notification, _instant, root, laidOutMs: _laidOutMs);
    }
  }

  /// The route on view changed from [was] to [now].
  void routeChanged(Route<dynamic> was, Route<dynamic> now) {
    if (_box case final root?) _screens.changed(was, now, _instant, root);
  }

  /// Another tab is on view: whatever was sliding in the first one is not.
  void screensSwapped() => _screens.drop();

  /// Right after a frame is painted. True when something just stopped.
  bool onFrame() {
    final root = _box;
    if (root == null) return false;
    _frameMs = _frameTime;
    final rested = _lists.onFrame(_frameMs, root);
    return _screens.onFrame(_frameMs, root) || rested;
  }

  /// The movements since [from], timed from [origin], or null without any.
  Map<String, Object?>? toJson(DateTime origin, {required DateTime from}) {
    final zero = origin.millisecondsSinceEpoch;
    final since = from.millisecondsSinceEpoch;
    var room = maxNumbers;
    List<Object?> newest<T>(
      List<T> items,
      int Function(T) endMs,
      (Object?, int) Function(T) pack,
    ) {
      final out = <Object?>[];
      for (final item in items.reversed) {
        // By when they started, so an old one may still have ended later.
        if (endMs(item) < since) continue;
        final (json, numbers) = pack(item);
        if (numbers > room) break;
        room -= numbers;
        out.add(json);
      }
      return out.reversed.toList();
    }

    for (final list in _lists.tracks) {
      list.offset.close();
    }
    for (final finger in _fingers.tracks) {
      finger.path.close();
    }
    final moves = newest(
      _screens.tracks,
      (m) => m.top.endMs,
      (m) => m.pack(zero),
    );
    final scrolled = [
      for (final list in _lists.tracks)
        if (!list.offset.isEmpty && !list.offset.still) list,
    ];
    final moved = {for (final list in scrolled) list.id};
    final scrolls = newest(
      scrolled,
      (s) => s.offset.endMs,
      (s) => s.pack(zero, moved),
    );
    final touches = newest(
      _fingers.tracks,
      (f) => f.endMs,
      (f) => f.pack(zero),
    );
    if (moves.isEmpty && scrolls.isEmpty && touches.isEmpty) return null;
    return {
      if (touches.isNotEmpty) 'touches': touches,
      if (scrolls.isNotEmpty) 'scrolls': scrolls,
      if (moves.isNotEmpty) 'moves': moves,
    };
  }

  /// Lets go of whatever is moving; what was measured stays.
  void rest() {
    _fingers.rest();
    _lists.rest();
    _screens.drop();
    _frames.forget();
  }

  void clear() {
    rest();
    _fingers.tracks.clear();
    _lists.tracks.clear();
    _screens.tracks.clear();
  }

  RenderBox? get _box {
    final root = _root();
    return root != null && root.hasSize && !root.size.isEmpty ? root : null;
  }

  int get _nowMs => _clock().millisecondsSinceEpoch;

  /// When this frame was made, on the clock of the pictures.
  int get _frameTime => _frames.read(
    SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds,
  );

  /// When what is happening happens: with the frame, while one is being made.
  int get _instant =>
      SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle
      ? _nowMs
      : _frameTime;

  /// The frame the boxes of the app are of: the one on screen, until the next
  /// one is laid out. A moment ago when the app was still.
  int get _laidOutMs {
    final now = _instant;
    // A frame that took long to make has a picture that says a later time, and
    // what it shows had not moved by then.
    final at = math.max(_frameMs, _picturedMs);
    return (now - at).abs() <= MotionSeries.lookMs ? at : now - 1;
  }
}
