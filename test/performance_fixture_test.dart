import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/performance/frame_judge.dart';
import 'package:nabrila/src/performance/performance_log.dart';
import 'package:nabrila/src/performance/performance_report.dart';
import 'package:nabrila/src/performance/performance_rules.dart';
import 'package:nabrila/src/performance/screen_visit.dart';
import 'package:nabrila/src/phone_class.dart';

import 'support/fake_engine.dart';

/// What the SDK and the viewer must agree on: the limits of each measure and
/// the report the viewer reads (`tests/report-performance.test.ts`).
void main() {
  final fixture = jsonDecode(
    File('test/fixtures/performance.json').readAsStringSync(),
  ) as Map<String, Object?>;

  test('the limits are the ones the viewer has', () {
    final rules = <String, Level Function(num)>{
      'answer': PerformanceRules.answer,
      'wait': PerformanceRules.wait,
      'start': PerformanceRules.start,
    };
    final levels = fixture['levels']! as Map<String, Object?>;
    expect(levels.keys, unorderedEquals(rules.keys));
    levels.forEach((name, cases) {
      for (final [value as num, level] in (cases! as List).cast<List>()) {
        expect(rules[name]!(value).name, level, reason: '$name of $value');
      }
    });
    for (final [lost as num, moving as num, level]
        in (fixture['smoothness']! as List).cast<List>()) {
      expect(
        PerformanceRules.smoothness(lostMs: lost, movingMs: moving).name,
        level,
        reason: '$lost ms lost in $moving',
      );
    }
    expect(PerformanceRules.stallMs, fixture['stallMs']);
    expect(PerformanceRules.leastMovingMs, fixture['leastMovingMs']);
    expect(SlowPart.values.map((part) => part.name), fixture['parts']);
  });

  test('a session is written the way the viewer reads it', () {
    // To update the fixture: NABRILA_PRINT=<file> flutter test <this file>.
    if (Platform.environment['NABRILA_PRINT'] case final path?) {
      File(path).writeAsStringSync(jsonEncode(_session()));
    }
    expect(jsonDecode(jsonEncode(_session())), fixture['report']);
  });
}

/// Home, a tap that freezes the app, and a catalog that loads and scrolls.
Map<String, Object?> _session() {
  final log = PerformanceLog()
    ..startMicros = 2300000
    ..phoneClass = PhoneClass.low;
  final engine = FakeEngine(judge: FrameJudge());

  void screen(String route) =>
      log.screen(route, at: engine.now, firstFrame: engine.number);
  void move(int ms, {bool scrolling = false}) {
    final until = engine.now + ms * 1000;
    while (engine.now < until) {
      log.frame(engine.judged(scrolling: scrolling));
    }
    log.frame(engine.judged(moving: false, scrolling: scrolling));
  }

  screen('/home');
  move(400);
  engine.rest(1000);
  final tap = engine.now;
  log.tapped(tap);
  engine.busy(420);
  final late = engine.judged();
  log
    ..frame(late)
    ..blocked(tap, tap + 420000)
    ..answered(tap, late.shown - tap);
  move(200);
  engine.rest(1500);

  log.tapped(engine.now);
  engine.rest(20);
  screen('/catalog');
  final asked = engine.now;
  move(300);
  engine.rest(1200);
  log.request(Request(asked + 10000, engine.now));
  move(100);
  engine.rest(800);
  move(900, scrolling: true);
  log.frame(engine.judged(build: 300, scrolling: true));
  move(700, scrolling: true);
  log.frame(engine.judged(raster: 140, scrolling: true));
  move(600, scrolling: true);
  engine.rest(500);
  log
    ..sample(PhoneSample(at: asked, cpuMicros: 900000, memoryBytes: 180 << 20))
    ..sample(
      PhoneSample(
        at: engine.now,
        cpuMicros: 2900000,
        memoryBytes: 231 << 20,
        heat: 2,
        powerSave: true,
        lowMemory: true,
      ),
    )
    ..ownWork(OwnWork(asked, asked + 9000));

  return performanceJson(
    log,
    toReport: (micros) => micros ~/ 1000 - 1200,
    now: engine.now,
    build: 'profile',
    refreshRate: 59.94,
  )!;
}
