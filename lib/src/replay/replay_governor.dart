import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../phone_class.dart';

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

/// What holds the replay back: captures that take long on this phone, battery
/// saver, heat, or little memory.
enum PaceReason { slow, battery, heat, memory }

/// How the replay records now.
@immutable
class ReplayMode {
  const ReplayMode(
    this.scale,
    this.intervalMs, {
    required this.paused,
    required this.videoAllowed,
    this.why,
    this.tookMs,
  });

  /// Share of the full capture size: 1 or 2/3.
  final double scale;

  /// Time between frames.
  final int intervalMs;

  /// No frames at all until the phone is better.
  final bool paused;

  /// Whether a video may be written: with little free disk the report goes
  /// without one.
  final bool videoAllowed;

  /// Why it records with less than phones like this one usually can, or null
  /// when nothing holds it back.
  final PaceReason? why;

  /// How long each capture was taking when that made it record less.
  final int? tookMs;

  @override
  bool operator ==(Object other) =>
      other is ReplayMode &&
      other.scale == scale &&
      other.intervalMs == intervalMs &&
      other.paused == paused &&
      other.videoAllowed == videoAllowed &&
      other.why == why &&
      other.tookMs == tookMs;

  @override
  int get hashCode =>
      Object.hash(scale, intervalMs, paused, videoAllowed, why, tookMs);

  @override
  String toString() =>
      'ReplayMode($scale, ${intervalMs}ms, paused: $paused, video: $videoAllowed, why: ${why?.name}, took: $tookMs)';
}

/// What a phone keeps up with: its [step], 0 being the one that records the
/// most, and its [patience], how many captures in a row it has to do well
/// before it tries the step above. Kept between runs, so a phone does not
/// have to find it out again every time.
@immutable
class Pace {
  const Pace(this.step, this.patience);

  final int step;
  final int patience;

  @override
  bool operator ==(Object other) =>
      other is Pace && other.step == step && other.patience == patience;

  @override
  int get hashCode => Object.hash(step, patience);

  @override
  String toString() => 'Pace($step, $patience)';
}

/// What a step records with: the share of the full size of its pictures, and
/// how many times the usual wait there is between two of them.
typedef PaceStep = ({double scale, int wait});

/// The replay's rule for a phone that struggles (T-52): it never makes the
/// app slower to keep recording. Captures that take long lower the size once
/// and then the rate, a hot phone or battery saver takes the lowest rate, a
/// critical temperature or low memory pauses it, and little free disk drops
/// the video.
///
/// It never goes below a size that can be read. The movement between two
/// pictures is measured, so fewer of them hardly show, and smaller ones do:
/// against the real screen, a third of them at 1x look more alike than all at half
/// that size. And on a phone that is busy drawing the app a smaller one takes
/// as long (architecture.md, section 3.18).
///
/// One slow capture is not a slow phone: the first one after the app opens
/// pays for what the others reuse, and any phone trips now and then. What
/// counts is what they usually take, the middle one of the last five (T-65).
///
/// It learns what the phone keeps up with (T-66). Fast captures try the step
/// above, and each time that fails the next try waits twice as long, so a
/// phone does not go up and down all day. What it learned starts the next run,
/// but with little patience: after a bad day a few good captures are enough
/// to climb back.
///
/// A port of `ReplayGovernor` (Kotlin and Swift) in
/// `packages/nabrila-native`, with the same constants and the same tests.
class ReplayGovernor {
  ReplayGovernor({this.baseIntervalMs = 1000});

  /// The most of a second a phone may spend on a picture. One that takes
  /// longer goes a step down, where it may take as much of a longer wait.
  static const double slowMs = 40.0;

  /// Below this free disk no video is written.
  static const int minFreeDisk = 200 * 1024 * 1024;

  /// 1.5x density, 1x, and then 1x less often.
  static const List<PaceStep> steps = [
    (scale: 1, wait: 1),
    (scale: 2 / 3, wait: 1),
    (scale: 2 / 3, wait: 2),
    (scale: 2 / 3, wait: 4),
  ];

  /// The step where a phone of each class begins when nobody knows how it
  /// did before.
  static int usualStep(PhoneClass phone) => switch (phone) {
    PhoneClass.high => 0,
    PhoneClass.normal => 1,
    PhoneClass.low => 2,
  };

  /// Captures in a row that let a phone try the step above: at first, at the
  /// most, and at the most when the app opens.
  static const int leastPatience = 2;
  static const int mostPatience = 32;
  static const int mostPatienceAtStart = 4;

  /// Captures after which a step up is there to stay.
  static const int heldAfter = 16;

  /// How many of the last captures say what one usually takes.
  static const int _seen = 5;

  final int baseIntervalMs;
  int _usual = usualStep(PhoneClass.normal);
  late int _step = _usual;
  int _patience = leastPatience;

  /// What the last captures took, all of them at this step.
  final ListQueue<double> _took = ListQueue<double>();

  /// What they were taking when the phone went a step down.
  int? _slowness;

  /// Captures since the last step, and whether that step was a try upwards.
  int _since = 0;
  bool _trying = false;
  bool _measured = false;

  /// What to remember for the next run; null while it learned nothing.
  Pace? get pace => _measured ? Pace(_step, _patience) : null;

  /// Says where to begin: what the phone kept up with the [last] time or,
  /// when nobody knows, the usual of its class. Once there are captures they
  /// know better, and only the class is taken.
  void begin(PhoneClass phone, [Pace? last]) {
    _usual = usualStep(phone);
    if (_measured) return;
    _step = (last?.step ?? _usual).clamp(0, steps.length - 1);
    _patience = (last?.patience ?? leastPatience).clamp(
      leastPatience,
      mostPatienceAtStart,
    );
  }

  /// Records how long one capture took, in milliseconds, on a phone that said
  /// [signals]. A phone under stress takes them at another step, which says
  /// nothing about its own.
  void captured(num ms, [Signals signals = const Signals()]) {
    final value = ms.toDouble();
    if (!value.isFinite || value < 0 || _stress(signals) != null) return;
    _measured = true;
    _since++;
    _took.addLast(value);
    if (_took.length > _seen) _took.removeFirst();
    if (_trying && _since >= heldAfter) {
      _trying = false;
      _patience = leastPatience;
    }
    // Between two captures in the middle, the one that takes no step.
    final sorted = [..._took]..sort();
    final least = sorted[(sorted.length - 1) ~/ 2];
    final most = sorted[sorted.length ~/ 2];
    if (_since > 1 && _step < steps.length - 1 && least > _limit(_step)) {
      if (_trying) _patience = math.min(_patience * 2, mostPatience);
      _slowness = _whole(least);
      _move(1);
    } else if (_step > 0 && _since >= _patience && most < _room(_step)) {
      _move(-1);
    } else if (_since > 1) {
      _slowness ??= _whole(least);
    }
  }

  /// A clock gone mad says nothing worth a crash.
  static int _whole(double ms) => math.min(ms, 86400000).round();

  /// The most a capture may take at a step.
  static double _limit(int step) => slowMs * steps[step].wait;

  /// What a capture takes, at the most, on a phone that has room for the step
  /// above: the same picture more often, or a larger one that takes longer.
  static double _room(int step) =>
      _limit(step - 1) *
      (steps[step - 1].scale == steps[step].scale ? 0.75 : 0.5);

  void _move(int by) {
    _step += by;
    _trying = by < 0;
    _since = 0;
    _took.clear();
  }

  ReplayMode mode(Signals signals) {
    final free = signals.freeDiskBytes;
    final stress = _stress(signals);
    final (:scale, :wait) = stress == null ? steps[_step] : steps.last;
    final slow = stress == null && _step > _usual;
    return ReplayMode(
      scale,
      baseIntervalMs * wait,
      paused: signals.lowMemory || signals.thermal >= 3,
      videoAllowed: free == null || free >= minFreeDisk,
      why: slow ? PaceReason.slow : stress,
      tookMs: slow ? _slowness : null,
    );
  }

  static PaceReason? _stress(Signals signals) {
    if (signals.lowMemory) return PaceReason.memory;
    if (signals.thermal >= 2) return PaceReason.heat;
    return signals.powerSave ? PaceReason.battery : null;
  }
}
