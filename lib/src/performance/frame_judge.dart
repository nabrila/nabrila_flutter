import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

/// What took the longest in a picture that came late.
enum SlowPart {
  /// The app's Dart code building, laying out and painting widgets.
  build,

  /// Turning what was painted into pixels, on the raster thread.
  raster,

  /// The app's thread was busy with something else and the picture waited.
  busy,
}

/// What the framework knew while it made a picture, kept until the engine
/// says how long it took (up to a second later).
class FrameMark {
  const FrameMark({
    required this.number,
    required this.target,
    required this.moving,
    this.scrolling = false,
    this.ours = false,
    this.finger,
  });

  final int number;

  /// When the screen would refresh next, in microseconds of the engine's
  /// clock.
  final int target;

  /// The app had already asked for the next picture: something moves.
  final bool moving;
  final bool scrolling;

  /// Only the SDK asked for it: to copy the screen, or to move its light.
  final bool ours;

  /// When the app heard of the finger that drags the list of this picture:
  /// the last time before the picture before it, and the first since then.
  /// Null when no finger drags it, or when it has just begun.
  final ({int shown, int next})? finger;
}

/// A stretch in which the app's thread did one thing and nothing else, in
/// microseconds of the engine's clock.
typedef Busy = ({int start, int end});

/// Time the SDK itself took from the app to copy the screen for the replay,
/// in microseconds of the engine's clock. [uiEnd] is when it let go of the
/// app's thread and [end] when the copy was ready.
class OwnWork {
  OwnWork(this.start, this.uiEnd) : end = uiEnd;

  final int start;
  final int uiEnd;
  int end;
}

/// A picture of the app and how late it reached the screen, in microseconds.
class JudgedFrame {
  const JudgedFrame({
    required this.number,
    required this.began,
    required this.from,
    required this.shown,
    required this.moving,
    required this.scrolling,
    required this.ours,
    required this.lost,
    required this.own,
    required this.build,
    required this.raster,
    required this.busy,
    this.first = false,
  });

  final int number;

  /// The first picture of the app: how long it took is part of the start.
  final bool first;

  /// When the app was told to make it.
  final int began;

  /// Since when the screen was waiting for it: the picture before it or, if
  /// nothing was moving, the moment it was asked for.
  final int from;

  /// When it reached the screen.
  final int shown;

  /// How long the screen was moving up to it; what was [lost] is part of it.
  final int moving;
  final bool scrolling;

  /// See [FrameMark.ours].
  final bool ours;

  /// How late it was because of the app. What the SDK caused is in [own].
  final int lost;
  final int own;

  final int build;
  final int raster;
  final int busy;

  /// The same picture as the first of the app: what it took is the start,
  /// which the report tells apart, and not a freeze.
  JudgedFrame get asStart => JudgedFrame(
    number: number,
    began: began,
    from: from,
    shown: shown,
    moving: moving - lost - own,
    scrolling: scrolling,
    ours: ours,
    lost: 0,
    own: 0,
    build: build,
    raster: raster,
    busy: busy,
    first: true,
  );

  SlowPart get part {
    if (busy > build && busy > raster) return SlowPart.busy;
    return raster > build ? SlowPart.raster : SlowPart.build;
  }
}

/// Decides how late each picture reached the screen, the way a person sees
/// it: while something moves, every refresh of the screen without a new
/// picture is time lost.
///
/// A picture takes a refresh to be seen and they leave in order, one per
/// refresh. A slow one shows as a gap to the one before it, and the pictures
/// after it, delayed by the same wait, are not counted again. Nothing is lost
/// while the app rests: the screen has nothing new to show.
///
/// A list under a finger moves only when the finger does, so its pictures are
/// due when the app hears of it and not on every refresh.
class FrameJudge {
  int? _shown;
  int _vsync = 0;
  int _buildStart = 0;
  int _buildEnd = 0;
  int _rasterEnd = 0;
  int _period = 16667;
  bool _moving = false;

  /// The app left the screen or came back: the next picture follows nothing.
  void reset() {
    _shown = null;
    _moving = false;
  }

  /// Since when the finger of [mark] was asking for its picture; null without
  /// one.
  ///
  /// While the app's thread is busy the phone keeps the touches, and once it
  /// is free it hands over the last one only. So one that comes right after
  /// the thread was held for longer than a refresh was there from the start.
  /// Any other came in its own time, and its picture began at [vsync]: a slow
  /// finger is not a slow app.
  int? _askedBy(FrameMark? mark, Iterable<Busy> busy, int period, int vsync) {
    final finger = mark?.finger;
    if (finger == null) return null;
    var first = finger.next;
    var asked = vsync;
    final held = [
      ...busy,
      (start: _buildStart, end: _buildEnd),
    ].where((b) => b.end - b.start > period).toList();
    held.sort((a, b) => b.end - a.end);
    for (final (:start, :end) in held) {
      if (end > finger.next + period || first - end > period) continue;
      first = math.min(first, start);
      asked = math.max(first, finger.shown + period);
    }
    return asked;
  }

  /// [mark] is null for a picture the framework did not make: the engine
  /// repeats the last one when only a texture changed (a video, a camera).
  /// [busy]: when something held the app's thread lately, besides building.
  JudgedFrame judge(
    FrameTiming timing,
    FrameMark? mark, {
    Iterable<OwnWork> own = const [],
    Iterable<Busy> busy = const [],
  }) {
    final vsync = timing.timestampInMicroseconds(FramePhase.vsyncStart);
    final buildStart = timing.timestampInMicroseconds(FramePhase.buildStart);
    final buildEnd = timing.timestampInMicroseconds(FramePhase.buildFinish);
    final rasterStart = timing.timestampInMicroseconds(FramePhase.rasterStart);
    final rasterEnd = timing.timestampInMicroseconds(FramePhase.rasterFinish);
    // From 30 to 240 pictures a second, as the screen says each time.
    if (mark != null) _period = (mark.target - vsync).clamp(4100, 33400);
    final period = _period;

    final before = _shown;
    final finger = _moving ? null : _askedBy(mark, busy, period, vsync);
    final follows = before != null && (_moving || finger != null);
    // Ready just past a refresh: a tick of noise is not a refresh lost.
    final refreshes = math.max(1, ((rasterEnd - vsync) / period - 0.05).ceil());
    final alone = vsync + refreshes * period;
    // In order, and never more than two pictures waiting for their turn.
    final shown = follows
        ? math.min(math.max(alone, before + period), alone + 2 * period)
        : alone;
    final due = follows
        ? math.max(before + period, (finger ?? 0) + 2 * period)
        : vsync + 2 * period;
    var lost = math.max(0, shown - due);
    if (lost < period ~/ 2) lost = 0;

    final asked = follows
        ? math.min(vsync, math.max(_vsync, finger ?? 0) + period)
        : vsync;
    final free = math.max(asked, _buildEnd);
    var ownUi = 0;
    var ownRaster = 0;
    for (final work in own) {
      ownUi += _overlap(work.start, work.uiEnd, free, buildStart);
      ownRaster += _overlap(
        work.start,
        work.end,
        math.max(buildEnd, _rasterEnd),
        rasterStart,
      );
    }
    var ours = math.min(lost, ownUi + ownRaster);
    var theirs = lost - ours;
    if (theirs < period ~/ 2) {
      theirs = 0;
      ours = lost;
    }

    final moving = follows && finger == null ? shown - before : lost + period;
    _shown = shown;
    _vsync = vsync;
    _buildStart = buildStart;
    _buildEnd = buildEnd;
    _rasterEnd = rasterEnd;
    _moving = mark?.moving ?? false;
    return JudgedFrame(
      number: timing.frameNumber,
      began: vsync,
      from: follows ? shown - moving : vsync,
      shown: shown,
      moving: moving,
      scrolling: mark?.scrolling ?? false,
      ours: mark?.ours ?? false,
      lost: theirs,
      own: ours,
      build: buildEnd - buildStart,
      raster: math.max(0, rasterEnd - buildEnd - ownRaster),
      busy: math.max(0, buildStart - free - ownUi),
    );
  }

  static int _overlap(int start, int end, int from, int to) =>
      math.max(0, math.min(end, to) - math.max(start, from));
}
