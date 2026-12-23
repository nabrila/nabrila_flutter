import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'frame_judge.dart';
import 'performance_log.dart';
import 'performance_rules.dart';

/// How the app ran in its last seconds, for the light on the screen. Null is
/// what was not measured, never what went well.
@immutable
class LiveReading {
  const LiveReading({
    this.movingMs = 0,
    this.lostMs = 0,
    this.tapMs,
    this.stallMs,
    this.readyMs,
    this.requestMs,
    this.cpu,
    this.memoryMb,
    this.heat = 0,
    this.powerSave = false,
    this.lowMemory = false,
  });

  /// How long something moved, and how much of it reached the screen late.
  final double movingMs;
  final double lostMs;

  /// The last answer to a tap and the longest freeze.
  final int? tapMs;
  final int? stallMs;

  /// Until this screen had everything on it, and its slowest request.
  final int? readyMs;
  final int? requestMs;

  /// How the phone is doing. It explains a slow app, so it has no color.
  final int? cpu;
  final int? memoryMb;
  final int heat;
  final bool powerSave;
  final bool lowMemory;

  /// Moving less than this says nothing.
  bool get _moved => movingMs >= PerformanceRules.leastMovingMs;

  /// How much of the movement reached the screen on time, as a percentage.
  double? get smoothPercent =>
      _moved ? (100 - lostMs * 100 / movingMs).clamp(0, 100).toDouble() : null;

  Level? get smoothLevel => _moved
      ? PerformanceRules.smoothness(lostMs: lostMs, movingMs: movingMs)
      : null;
  Level? get tapLevel => _level(tapMs, PerformanceRules.answer);
  Level? get stallLevel => _level(stallMs, PerformanceRules.answer);
  Level? get readyLevel => _level(readyMs, PerformanceRules.wait);
  Level? get requestLevel => _level(requestMs, PerformanceRules.wait);

  /// The worst of all, or null while nothing was measured.
  Level? get level {
    Level? worst;
    for (final one in [
      smoothLevel,
      tapLevel,
      stallLevel,
      readyLevel,
      requestLevel,
    ]) {
      if (one != null) worst = worst?.worst(one) ?? one;
    }
    return worst;
  }

  static Level? _level<T extends num>(T? value, Level Function(T) rule) =>
      value == null ? null : rule(value);

  Object get _shown => (
    (smoothPercent?.toStringAsFixed(1), smoothLevel),
    tapMs,
    stallMs,
    readyMs,
    requestMs,
    cpu,
    memoryMb,
    (heat, powerSave, lowMemory),
  );

  @override
  bool operator ==(Object other) =>
      other is LiveReading && other._shown == _shown;

  @override
  int get hashCode => _shown.hashCode;
}

/// The last [window] of the app, up to the last thing that happened: at rest
/// nothing new comes, so the reading stays as the person left it.
class LiveWindow {
  /// Microseconds.
  static const int window = 10000000;
  static const int _step = 1000000;

  final Queue<_Second> _seconds = ListQueue();

  void frame(JudgedFrame frame) {
    if (frame.ours && frame.lost == 0) return;
    var last = _seconds.isEmpty ? null : _seconds.last;
    if (last == null || frame.from - last.at >= _step) {
      _seconds.addLast(last = _Second(frame.from));
      if (_seconds.length > window ~/ _step + 1) _seconds.removeFirst();
    }
    last
      ..moving += frame.moving
      ..lost += frame.lost;
  }

  void clear() => _seconds.clear();

  LiveReading read(PerformanceLog log, {required int now}) {
    // A new screen starts clean: what the one before did is in the report.
    final visit = log.current;
    final since = math.max(now - window, visit?.asked ?? 0);
    var moving = 0, lost = 0;
    for (final second in _seconds) {
      if (second.at < since) continue;
      moving += second.moving;
      lost += second.lost;
    }
    final phone = log.phone.isEmpty ? null : log.phone.last;
    final ready = visit?.readyAt(log.requests, now: now);
    return LiveReading(
      movingMs: moving / 1000,
      lostMs: lost / 1000,
      tapMs: _ms(log.taps.where((t) => t.at >= since).lastOrNull?.micros),
      stallMs: _ms(
        log.stalls
            .where((s) => s.to >= since)
            .fold<int?>(null, (worst, s) => math.max(worst ?? 0, s.lost)),
      ),
      readyMs: ready == null ? null : _ms(ready - visit!.asked),
      requestMs: _ms(
        // One that is on its way has made the person wait this long already.
        log.requests
            .where((r) => (r.end ?? now) >= since)
            .fold<int?>(
              null,
              (worst, r) => math.max(worst ?? 0, (r.end ?? now) - r.start),
            ),
      ),
      cpu: log.cpu,
      memoryMb: phone?.memoryBytes == null
          ? null
          : phone!.memoryBytes! ~/ (1024 * 1024),
      heat: phone?.heat ?? 0,
      powerSave: phone?.powerSave ?? false,
      lowMemory: phone?.lowMemory ?? false,
    );
  }

  static int? _ms(int? micros) =>
      micros == null ? null : (micros / 1000).round();
}

class _Second {
  _Second(this.at);

  final int at;
  int moving = 0;
  int lost = 0;
}
