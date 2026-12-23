import 'dart:collection';
import 'dart:math' as math;

import 'replay_governor.dart';

/// When something held the replay back and why, for the report: a video that
/// skips a few seconds because the phone was short of memory must not look
/// like an app that froze.
class PaceLog {
  /// Changes kept, the newest: a phone that comes and goes says it all in a
  /// few.
  static const int maxChanges = 60;

  final ListQueue<({DateTime at, ReplayMode mode})> _changes = ListQueue();

  /// The replay records like [mode] from [at] on.
  void note(DateTime at, ReplayMode mode) {
    final last = _changes.lastOrNull?.mode;
    if (last != null &&
        last.why == mode.why &&
        last.paused == mode.paused &&
        last.scale == mode.scale &&
        last.intervalMs == mode.intervalMs &&
        last.tookMs == mode.tookMs) {
      return;
    }
    _changes.addLast((at: at, mode: mode));
    if (_changes.length > maxChanges) _changes.removeFirst();
  }

  /// Every stretch in which something held it back between [from] and [until],
  /// oldest first, with its `tMs` counted from [origin]; null without any. A
  /// stretch says the least it recorded with.
  List<Map<String, Object?>>? toJson(
    DateTime origin, {
    required DateTime from,
    required DateTime until,
  }) {
    final out = <Map<String, Object?>>[];
    ({DateTime at, ReplayMode mode})? open;
    void close(DateTime end) {
      final (:at, :mode) = open!;
      open = null;
      final start = at.isBefore(from) ? from : at;
      if (!end.isAfter(start)) return;
      out.add({
        'tMs': start.difference(origin).inMilliseconds,
        'ms': end.difference(start).inMilliseconds,
        'why': mode.why!.name,
        if (mode.paused)
          'paused': true
        else ...{
          'scale': (mode.scale * 100).round() / 100,
          'everyMs': mode.intervalMs,
          'tookMs': ?mode.tookMs,
        },
      });
    }

    for (final change in _changes) {
      final mode = change.mode;
      final now = open?.mode;
      final same =
          now != null && now.why == mode.why && now.paused == mode.paused;
      if (same) {
        final more = mode.scale > now.scale || mode.intervalMs < now.intervalMs;
        if (!more) open = (at: open!.at, mode: mode);
        continue;
      }
      if (now != null) close(change.at);
      if (mode.why != null) open = change;
    }
    if (open != null) close(until);
    return out.isEmpty ? null : out.sublist(math.max(0, out.length - 30));
  }
}
