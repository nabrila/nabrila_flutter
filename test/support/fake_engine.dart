import 'dart:math' as math;
import 'dart:ui' show FrameTiming;

import 'package:nabrila/src/performance/frame_judge.dart';

/// Makes pictures the way Flutter's engine does: one per refresh of the
/// screen, built on one thread and drawn on another, each waiting for its
/// turn. Times in microseconds.
class FakeEngine {
  FakeEngine({this.period = 16667, this.judge});

  final int period;
  final FrameJudge? judge;
  int now = 1000000;
  int _uiFree = 0;
  int _rasterFree = 0;
  int number = 0;

  /// Nothing asks for a picture for [ms].
  void rest(int ms) => now += ms * 1000;

  /// The app's thread does something else for [ms], from now on.
  void busy(int ms) => _uiFree = math.max(_uiFree, now) + ms * 1000;

  /// A picture that takes [build] and [raster] ms. [moving]: the app already
  /// wants the next one.
  (FrameTiming, FrameMark) frame({
    double build = 4,
    double raster = 5,
    bool moving = true,
    bool scrolling = false,
    bool ours = false,
    ({int shown, int next})? finger,
  }) {
    // The screen refreshes on a fixed beat; the app asks for the next one
    // once its thread is free.
    final asked = math.max(now, _uiFree);
    final vsync = (asked / period).ceil() * period;
    final buildStart = math.max(vsync, _uiFree) + 300;
    final buildEnd = buildStart + (build * 1000).round();
    final rasterStart = math.max(buildEnd, _rasterFree) + 100;
    final rasterEnd = rasterStart + (raster * 1000).round();
    _uiFree = buildEnd;
    _rasterFree = rasterEnd;
    // Two pictures at most wait to be drawn.
    now = math.max(buildEnd, rasterEnd - period);
    final n = number++;
    return (
      FrameTiming(
        vsyncStart: vsync,
        buildStart: buildStart,
        buildFinish: buildEnd,
        rasterStart: rasterStart,
        rasterFinish: rasterEnd,
        rasterFinishWallTime: rasterEnd,
        frameNumber: n,
      ),
      FrameMark(
        number: n,
        target: vsync + period,
        moving: moving,
        scrolling: scrolling,
        ours: ours,
        finger: finger,
      ),
    );
  }

  /// The raster thread draws something for the SDK for [ms].
  void drawForUs(int ms) => _rasterFree += ms * 1000;

  int get rasterFree => _rasterFree;

  /// A finger drags a list for [ms], and the list moves only when the app
  /// hears of it. The phone tells every [every] microseconds, [late] after it
  /// happened, and while the app's thread is busy it keeps the touches and
  /// hands over one. [work] is called before each picture, to keep the thread
  /// busy with something else.
  List<JudgedFrame> drag({
    int ms = 1000,
    int every = 8333,
    int late = 0,
    double build = 4,
    double raster = 5,
    Busy? Function(int picture)? work,
  }) {
    final frames = <JudgedFrame>[];
    final busy = <Busy>[];
    final end = now + ms * 1000;
    var touch = now + late;
    int? shown;
    while (touch < end) {
      final doing = work?.call(frames.length);
      if (doing != null) {
        busy.add(doing);
        _uiFree = math.max(_uiFree, doing.end);
      }
      final heard = math.max(touch, _uiFree);
      final vsync = (math.max(heard, now) / period).ceil() * period;
      var last = heard;
      while (touch <= vsync) {
        last = math.max(last, touch);
        touch += every;
      }
      now = math.max(now, heard);
      frames.add(
        judged(
          build: build,
          raster: raster,
          moving: false,
          scrolling: true,
          finger: shown == null ? null : (shown: shown, next: heard),
          busy: busy,
        ),
      );
      shown = last;
    }
    return frames;
  }

  /// [frame] straight through [judge].
  JudgedFrame judged({
    double build = 4,
    double raster = 5,
    bool moving = true,
    bool scrolling = false,
    bool ours = false,
    ({int shown, int next})? finger,
    List<OwnWork> own = const [],
    List<Busy> busy = const [],
  }) {
    final (timing, mark) = frame(
      build: build,
      raster: raster,
      moving: moving,
      scrolling: scrolling,
      ours: ours,
      finger: finger,
    );
    return judge!.judge(timing, mark, own: own, busy: busy);
  }
}
