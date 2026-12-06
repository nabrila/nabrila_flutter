import 'package:flutter/foundation.dart';

/// What the phone says right now; read by the native side on a device, made
/// up in tests. The same fields as `Signals` of the shared native core
/// (`packages/nabrila-native`).
@immutable
class Signals {
  const Signals({
    this.lowMemory = false,
    this.powerSave = false,
    this.thermal = 0,
    this.freeDiskBytes,
  });

  final bool lowMemory;
  final bool powerSave;

  /// 0 nominal, 1 fair, 2 serious, 3 critical.
  final int thermal;

  /// Free bytes on the app's disk, or null when the system does not say.
  final int? freeDiskBytes;
}

/// How the replay records now.
@immutable
class ReplayMode {
  const ReplayMode(
    this.scale,
    this.intervalMs, {
    required this.paused,
    required this.videoAllowed,
  });

  /// Share of the base capture size: 1.0, 0.75 or 0.5.
  final double scale;

  /// Time between frames.
  final int intervalMs;

  /// No frames at all until the phone is better.
  final bool paused;

  /// Whether a video may be written: with little free disk the report goes
  /// without one.
  final bool videoAllowed;

  @override
  bool operator ==(Object other) =>
      other is ReplayMode &&
      other.scale == scale &&
      other.intervalMs == intervalMs &&
      other.paused == paused &&
      other.videoAllowed == videoAllowed;

  @override
  int get hashCode => Object.hash(scale, intervalMs, paused, videoAllowed);

  @override
  String toString() =>
      'ReplayMode($scale, ${intervalMs}ms, paused: $paused, video: $videoAllowed)';
}

/// The replay's rule for a phone that struggles (T-52): it never makes the
/// app slower to keep recording. A slow capture (its average over the last
/// frames) steps the size down, a hot phone or battery saver halves size and
/// rate, a critical temperature or low memory pauses it, and little free
/// disk drops the video. It steps back up only when captures are fast again.
///
/// A port of `ReplayGovernor` (Kotlin and Swift) in
/// `packages/nabrila-native`, with the same constants and the same tests.
class ReplayGovernor {
  ReplayGovernor({this.baseIntervalMs = 1000});

  /// A capture slower than this, on average, takes a step down.
  static const double slowMs = 40.0;

  /// Below this free disk no video is written.
  static const int minFreeDisk = 200 * 1024 * 1024;

  static const List<double> _scales = [1.0, 0.75, 0.5];

  final int baseIntervalMs;
  double _averageMs = 0;
  int _level = 0;

  /// Records how long one capture took, in milliseconds.
  void captured(num ms) {
    final value = ms.toDouble();
    if (!value.isFinite || value < 0) return;
    _averageMs = _averageMs == 0 ? value : _averageMs * 0.7 + value * 0.3;
    if (_averageMs > slowMs && _level < 2) {
      _level++;
    } else if (_averageMs < slowMs / 2 && _level > 0) {
      _level--;
    }
  }

  ReplayMode mode(Signals signals) {
    final free = signals.freeDiskBytes;
    final videoAllowed = free == null || free >= minFreeDisk;
    if (signals.lowMemory || signals.thermal >= 3) {
      return ReplayMode(
        _scales[2],
        baseIntervalMs * 2,
        paused: true,
        videoAllowed: videoAllowed,
      );
    }
    final stressed = signals.powerSave || signals.thermal >= 2;
    final step = stressed ? 2 : _level;
    final interval = step >= 2 ? baseIntervalMs * 2 : baseIntervalMs;
    return ReplayMode(
      _scales[step],
      interval,
      paused: false,
      videoAllowed: videoAllowed,
    );
  }
}
