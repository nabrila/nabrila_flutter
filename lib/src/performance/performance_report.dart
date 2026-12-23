import 'frame_judge.dart';
import 'performance_log.dart';
import 'screen_visit.dart';

/// The `performance` part of a report (architecture.md, section 3.19), or
/// null when nothing was measured. [toReport] turns the engine's
/// microseconds into the report's milliseconds, the clock of its events.
///
/// Lists of moments are flat and count from the one before, `[t0, ms, Δt,
/// ms, …]`, the way the movements of the replay do.
Map<String, Object?>? performanceJson(
  PerformanceLog log, {
  required int Function(int micros) toReport,
  required int now,
  required String build,
  required double refreshRate,
}) {
  final visits = log.visits.where((v) => v.frames > 0).toList();
  if (visits.isEmpty && log.stalls.isEmpty) return null;

  List<int> moments(Iterable<({int at, int micros})> items) {
    final out = <int>[];
    var before = 0;
    final inOrder = items.toList()..sort((a, b) => a.at - b.at);
    for (final item in inOrder) {
      final t = toReport(item.at);
      out.addAll([t - before, _ms(item.micros)]);
      before = t;
    }
    return out;
  }

  final late = moments(log.late.map((f) => (at: f.at, micros: f.lost)));
  final taps = moments(log.taps);
  final stalls = log.stalls.toList()..sort((a, b) => a.from - b.from);
  final start = log.startMicros;
  return {
    'build': build,
    'hz': refreshRate.round(),
    'phoneClass': ?log.phoneClass?.name,
    if (start != null) 'startMs': _ms(start),
    if (visits.isNotEmpty)
      'screens': [
        for (final visit in visits) _screen(visit, log, toReport, now),
      ],
    if (stalls.isNotEmpty)
      'stalls': [for (final stall in stalls) _stall(stall, toReport)],
    if (late.isNotEmpty) 'late': late,
    if (taps.isNotEmpty) 'taps': taps,
    if (log.phone.isNotEmpty) 'phone': _phone(log.phone, toReport),
    'own': {'ms': _ms(log.ownUiMicros), 'lostMs': _ms(log.ownLostMicros)},
  };
}

Map<String, Object?> _screen(
  ScreenVisit visit,
  PerformanceLog log,
  int Function(int) toReport,
  int now,
) {
  final opened = visit.opened;
  final ready = visit.readyAt(log.requests, now: now);
  final memory = visit.memoryBytes;
  return {
    'route': ?visit.route,
    'tMs': toReport(visit.at),
    'ms': _ms((visit.left ?? now) - visit.at),
    if (opened != null && !visit.withApp) 'openMs': _ms(opened - visit.asked),
    if (ready != null) 'readyMs': _ms(ready - visit.asked),
    'frames': visit.frames,
    if (visit.late > 0) 'late': visit.late,
    ..._fluency(visit.all),
    if (visit.scroll.moving > 0) 'scroll': _fluency(visit.scroll),
    if (visit.taps > 0) 'tapMs': _ms(visit.slowestTap),
    if (memory != null) 'memoryMb': _mb(memory),
  };
}

Map<String, Object?> _fluency(Fluency fluency) => {
  'movingMs': _ms(fluency.moving),
  if (fluency.lost > 0) ...{
    'lostMs': _ms(fluency.lost),
    'lostIn': {
      for (final part in SlowPart.values)
        if (fluency.lostIn[part] case final lost?) part.name: _ms(lost),
    },
    'worstMs': _ms(fluency.worst),
  },
};

Map<String, Object?> _stall(Stall stall, int Function(int) toReport) {
  final frame = stall.frame;
  return {
    'tMs': toReport(stall.from),
    'ms': _ms(stall.lost),
    'in': stall.part.name,
    if (frame != null && frame.scrolling) 'scroll': true,
    if (frame != null) ...{
      'buildMs': _ms(frame.build),
      'rasterMs': _ms(frame.raster),
      if (frame.busy >= 1000) 'busyMs': _ms(frame.busy),
    },
  };
}

/// How the phone was doing: the processor is the share of one core the app
/// used since the sample before.
List<Object?> _phone(
  Iterable<PhoneSample> samples,
  int Function(int) toReport,
) {
  final out = <Object?>[];
  PhoneSample? before;
  for (final sample in samples) {
    final cpu = before == null
        ? null
        : PerformanceLog.cpuBetween(before, sample);
    final memory = sample.memoryBytes;
    out.add({
      'tMs': toReport(sample.at),
      'cpu': ?cpu,
      if (memory != null) 'memoryMb': _mb(memory),
      if (sample.heat > 0) 'heat': sample.heat,
      if (sample.powerSave) 'powerSave': true,
      if (sample.lowMemory) 'lowMemory': true,
    });
    before = sample;
  }
  return out;
}

int _ms(int micros) => (micros / 1000).round();
int _mb(int bytes) => (bytes / (1024 * 1024)).round();

/// Names of [SlowPart] as the report spells them; the viewer reads the same.
const List<String> slowPartNames = ['build', 'raster', 'busy'];
