import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:io' show ProcessInfo;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../guard.dart';
import '../phone_class.dart';
import '../replay/replay_codec.dart';
import '../replay/replay_governor.dart' show Signals;
import 'frame_judge.dart';
import 'live_reading.dart';
import 'performance_log.dart';
import 'performance_report.dart';
import 'phone_use.dart';
import 'screen_visit.dart' show Request;

/// Measures how the app runs on this phone while a person uses it, and keeps
/// it for the report: how smoothly each screen moves, how long it takes to
/// answer a tap, to open and to load, and every time it freezes.
///
/// It takes the time of each picture from the engine, which already keeps
/// it. While the screen is still, all it does is read the CPU and the memory
/// in use every few seconds. For a second after a tap, an answer from the
/// network or a change of screen it also looks at whether the app's thread is
/// free ([_beatEvery]): that is when an app freezes with nothing moving to
/// show it.
class PerformanceMeter with WidgetsBindingObserver {
  PerformanceMeter({
    required this._clock,
    this._signals = _askSignals,
    this._use = PhoneUse.read,
    this._phoneClass = PhoneClass.read,
    int Function()? engineNow,
    this._frameNumber = _engineFrame,
    this._frameTarget = _engineTarget,
  }) : _now = engineNow ?? _timelineNow {
    _born = _now();
  }

  static int _timelineNow() => developer.Timeline.now;
  static int _engineFrame() =>
      PlatformDispatcher.instance.frameData.frameNumber;
  static int _engineTarget() =>
      SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
  static Future<Signals> _askSignals() => const ReplayCodec().signals();

  final DateTime Function() _clock;
  final Future<Signals> Function() _signals;
  final Future<PhoneUse> Function() _use;
  final Future<PhoneClass?> Function() _phoneClass;

  /// Microseconds of the clock that stamps the pictures and the touches.
  final int Function() _now;

  /// Number of the picture being made, and when the screen refreshes next.
  final int Function() _frameNumber;
  final int Function() _frameTarget;

  final PerformanceLog log = PerformanceLog();
  final LiveWindow _live = LiveWindow();
  final FrameJudge _judge = FrameJudge();
  final Queue<FrameMark> _marks = ListQueue();

  /// Counts up when new measures arrive; the light on the screen listens.
  /// Never for what the SDK drew itself: the light would call itself back.
  final ValueNotifier<int> changes = ValueNotifier(0);

  int get now => _now();

  /// How the app ran in its last seconds.
  LiveReading read() => _live.read(log, now: _now());

  static PerformanceMeter? _active;
  static WidgetsBinding? _hooked;
  bool _on = false;
  bool _paused = false;
  bool _ours = false;
  int _number = -1;
  bool _scrolled = false;

  bool get _measuring => _on && !_paused;

  /// How many scopes hold it: one that comes back under another key arrives
  /// before the one it takes the place of is gone.
  int _holders = 0;

  /// Starts measuring. A frame callback cannot be removed, so one is added
  /// per binding and calls the meter of the moment.
  void attach() {
    _holders++;
    if (_on) return;
    _on = true;
    _active = this;
    final binding = WidgetsBinding.instance..addObserver(this);
    binding.addTimingsCallback(_onTimings);
    if (!identical(_hooked, binding)) {
      _hooked = binding;
      binding.addPersistentFrameCallback((_) => _active?._onFrame());
    }
    unawaited(samplePhone());
    unawaited(
      SdkGuard.runAsync('performance.phone', () async {
        log.phoneClass ??= await _phoneClass();
      }),
    );
  }

  void detach() {
    if (!_on || --_holders > 0) return;
    _on = false;
    if (identical(_active, this)) _active = null;
    WidgetsBinding.instance
      ..removeObserver(this)
      ..removeTimingsCallback(_onTimings);
    _rest();
  }

  /// While the report sheet is open nothing on the screen is the app's.
  void pause() {
    _paused = true;
    _rest();
  }

  void resume() {
    _paused = false;
    _rest();
  }

  void clear() {
    log.clear();
    _live.clear();
    _rest();
  }

  /// Lets go of what is half measured: the next picture follows nothing.
  void _rest() {
    _judge.reset();
    _marks.clear();
    _scrolled = false;
    _fingerShown = _fingerNext = _fingerLast = null;
    _down.clear();
    _beat?.cancel();
    _beat = null;
    _tap = null;
  }

  /// The app is not on the screen: its thread may be put to sleep.
  bool _away = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      SdkGuard.run('performance.lifecycle', () {
        _away =
            state != AppLifecycleState.resumed &&
            state != AppLifecycleState.inactive;
        _rest();
      });

  // Pictures.

  /// The SDK is about to ask for a picture of its own.
  void willDraw() {
    if (!SchedulerBinding.instance.hasScheduledFrame) _ours = true;
  }

  /// Right after a picture is painted: only what the engine will not know.
  void _onFrame() {
    final (ours, scrolled) = (_ours, _scrolled);
    final (shown, next) = (_fingerShown, _fingerNext);
    _ours = false;
    _scrolled = false;
    if (next != null) {
      _fingerShown = _fingerLast;
      _fingerNext = null;
    }
    if (!_measuring) return;
    final scheduler = SchedulerBinding.instance;
    _number = _frameNumber();
    _marks.addLast(
      FrameMark(
        number: _number,
        target: _frameTarget(),
        moving: scheduler.hasScheduledFrame,
        scrolling: scrolled,
        ours: ours,
        finger: shown == null || next == null
            ? null
            : (shown: shown, next: next),
      ),
    );
    if (_marks.length > 600) _marks.removeFirst();
  }

  /// The engine hands over the times of up to a second of pictures at once.
  void _onTimings(List<FrameTiming> timings) =>
      SdkGuard.run('performance.frames', () {
        if (!_measuring) return;
        var theirs = false;
        for (final timing in timings) {
          final mark = _markOf(timing.frameNumber);
          var frame = _judge.judge(timing, mark, own: log.own, busy: log.busy);
          if (_firstShown == null) {
            frame = frame.asStart;
            _firstShown = frame.shown;
            _tellStart();
          }
          log.frame(frame);
          _live.frame(frame);
          theirs = theirs || !frame.ours;
          _answer(
            timing.frameNumber,
            timing.timestampInMicroseconds(FramePhase.rasterFinish),
          );
        }
        if (theirs) changes.value++;
      });

  FrameMark? _markOf(int number) {
    while (_marks.isNotEmpty && _marks.first.number < number) {
      _marks.removeFirst();
    }
    if (_marks.isEmpty || _marks.first.number != number) return null;
    return _marks.removeFirst();
  }

  // The start.

  /// When Dart began to run, when the process did, and the first picture.
  late final int _born;
  int? _processStart;
  int? _firstShown;

  /// A process this much older than its Dart code, or Dart code this much
  /// older than its first picture, was not started to show the app: a
  /// notification woke it up, or iOS got it ready ahead of time.
  static const int _longestWait = 10000000;

  void _tellStart() {
    final start = _processStart;
    final shown = _firstShown;
    if (start == null || shown == null || log.startMicros != null) return;
    if (_born - start > _longestWait || shown < start) return;
    if (shown - _born > _longestWait) return;
    log.startMicros = shown - start;
  }

  // Taps.

  final Map<int, Offset> _down = {};

  /// The tap that waits for its picture, and the first that can answer it.
  ({int at, int frame})? _tap;

  void pointerDown(PointerDownEvent event) {
    if (!_measuring) return;
    if (_down.length > 10) _down.clear();
    _down[event.pointer] = event.position;
    log.touched(_stampOf(event));
  }

  /// The phone stamps the touch, so one the app took a while to hear about
  /// counts from the finger.
  int _stampOf(PointerEvent event) {
    final now = _now();
    final stamp = event.timeStamp.inMicroseconds;
    return now - stamp >= 0 && now - stamp < 10000000 ? stamp : now;
  }

  void pointerCancel(PointerEvent event) => _down.remove(event.pointer);

  /// A finger left the screen. If it did not drag anything it was a tap, and
  /// what the app does with it runs right after this.
  void pointerUp(PointerUpEvent event) {
    final from = _down.remove(event.pointer);
    if (!_measuring || from == null) return;
    if ((event.position - from).distance > kTouchSlop) return;
    final at = _stampOf(event);
    log.tapped(at);
    final next = _number + 1;
    _tap = (at: at, frame: next);
    _watch(Duration.zero);
    Timer.run(() {
      // Nothing to draw, so there is no answer to wait for.
      final idle = !SchedulerBinding.instance.hasScheduledFrame;
      if (idle && _number < next && _tap?.frame == next) _tap = null;
    });
  }

  void _answer(int number, int at) {
    final tap = _tap;
    if (tap == null || number < tap.frame) return;
    _tap = null;
    log.answered(tap.at, at - tap.at);
  }

  // Lists.

  /// A list moved: the next picture shows it. Nothing waits for the list to
  /// say that it ended, since a page that closes half way never does. One that
  /// goes by jumps, as a strip of news does at every picture, is not a scroll.
  void onScroll(ScrollNotification notification) {
    final context = notification.context;
    if (context == null || !_measuring) return;
    if (notification is! ScrollUpdateNotification) return;
    final list = Scrollable.maybeOf(context)?.position;
    if (list?.isScrollingNotifier.value ?? false) _scrolled = true;
    if (notification.dragDetails == null) return;
    final now = _now();
    _fingerNext ??= now;
    _fingerLast = now;
    _watch(_beatEvery);
  }

  /// When the app heard of a finger that drags a list: the last time that is
  /// already painted, and the first and the last since then.
  int? _fingerShown;
  int? _fingerNext;
  int? _fingerLast;

  // Screens and requests.

  /// The app changes to [route], also half way through a picture. [painted]:
  /// the picture that was just painted already shows it.
  void screen(String route, {bool painted = false}) {
    if (!_measuring) return;
    log.screen(
      route,
      at: _now(),
      firstFrame: painted ? _number : _number + 1,
      painted: painted,
    );
    _watch(_beatEvery);
    unawaited(samplePhone());
  }

  /// A request that took [took] just got its answer, and nobody told when it
  /// went out.
  void request(Duration took) {
    if (!_measuring) return;
    final now = _now();
    log.request(Request(now - took.inMicroseconds, now));
    _watch(_beatEvery);
  }

  /// A request goes out. What it gives is for [callEnds].
  Request? callStarts() {
    if (!_measuring) return null;
    final request = Request(_now());
    log.request(request);
    return request;
  }

  /// Its answer, or the last of it, just arrived: the app reads it now.
  void callEnds(Request? request) {
    request?.end = _now();
    if (_measuring) _watch(_beatEvery);
  }

  // The app's thread.

  static const Duration _beatEvery = Duration(milliseconds: 50);
  static const int _watchFor = 1000000;
  Timer? _beat;
  int _beatDue = 0;
  int _watchUntil = 0;

  /// Looks at whether the thread is free, first after [wait].
  void _watch(Duration wait) {
    if (_away) return;
    final now = _now();
    if (_beat != null) _heard(now);
    _watchUntil = now + _watchFor;
    if (_beat != null && wait > Duration.zero) return;
    _beat?.cancel();
    _nextBeat(now, wait);
  }

  void _nextBeat(int now, Duration wait) {
    _beatDue = now + wait.inMicroseconds;
    _beat = Timer(wait, () {
      SdkGuard.run('performance.beat', () {
        final now = _now();
        _heard(now);
        if (now >= _watchUntil) {
          _beat = null;
          // By now the screen went still, or it did not.
          changes.value++;
        } else {
          _nextBeat(now, _beatEvery);
        }
      });
    });
  }

  /// A beat that comes late was waiting for the thread since it was due.
  void _heard(int now) {
    if (now <= _beatDue) return;
    log.blocked(_beatDue, now);
    _beatDue = now;
  }

  // The phone.

  int? _sampledAt;
  static const int _sampleGap = 5000000;

  /// Asks the phone how it is doing, at most once every [_sampleGap].
  Future<void> samplePhone() async {
    final now = _now();
    final last = _sampledAt;
    if (last != null && now - last < _sampleGap) return;
    _sampledAt = now;
    await phoneSays(await _signals());
  }

  /// What the phone answered, asked by the meter or by the replay.
  Future<void> phoneSays(Signals signals) =>
      SdkGuard.runAsync('performance.phone', () async {
        _sampledAt = _now();
        final use = await _use();
        final now = _now();
        final age = use.ageMicros;
        if (age != null && _processStart == null) {
          _processStart = now - age;
          _tellStart();
        }
        if (!_measuring) return;
        log.sample(
          PhoneSample(
            at: now,
            cpuMicros: use.cpuMicros,
            memoryBytes: use.memoryBytes ?? _residentMemory(),
            heat: signals.thermal,
            powerSave: signals.powerSave,
            lowMemory: signals.lowMemory,
          ),
        );
      });

  static int? _residentMemory() {
    try {
      return ProcessInfo.currentRss;
    } on Object {
      return null;
    }
  }

  // The report.

  /// The `performance` part of a report whose moments count from [origin].
  Map<String, Object?>? toJson(DateTime origin) {
    final now = _now();
    // How far the two clocks are from each other: neither ever jumps.
    final gap = _clock().microsecondsSinceEpoch - now;
    final zero = origin.microsecondsSinceEpoch;
    return performanceJson(
      log,
      toReport: (micros) => ((micros + gap - zero) / 1000).round(),
      now: now,
      build: kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug',
      refreshRate:
          PlatformDispatcher.instance.implicitView?.display.refreshRate ?? 60,
    );
  }
}
