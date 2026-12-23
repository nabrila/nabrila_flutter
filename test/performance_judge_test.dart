import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/performance/frame_judge.dart';

import 'support/fake_engine.dart';

int _lost(Iterable<JudgedFrame> frames) =>
    frames.fold(0, (sum, f) => sum + f.lost) ~/ 1000;

int _moving(Iterable<JudgedFrame> frames) =>
    frames.fold(0, (sum, f) => sum + f.moving) ~/ 1000;

void main() {
  FakeEngine engine({int period = 16667}) =>
      FakeEngine(period: period, judge: FrameJudge());

  List<JudgedFrame> smooth(FakeEngine e, int count) => [
    for (var i = 0; i < count; i++) e.judged(),
  ];

  for (final (name, period) in [('60', 16667), ('120', 8333)]) {
    test('pictures on every refresh lose nothing at $name Hz', () {
      final e = engine(period: period);
      final frames = [
        for (var i = 0; i < 200; i++) e.judged(build: 2, raster: 3),
      ];
      expect(_lost(frames), 0);
      expect(_moving(frames), closeTo(200 * period / 1000, 40));
    });

    test('one slow build shows as one gap at $name Hz', () {
      final e = engine(period: period);
      smooth(e, 20);
      final slow = e.judged(build: 120);
      final after = smooth(e, 20);
      expect(slow.lost / 1000, closeTo(120, 20));
      expect(slow.part, SlowPart.build);
      expect(
        _lost(after),
        lessThanOrEqualTo(period / 1000),
        reason: 'the wait is counted once',
      );
    });

    test('one slow raster shows as one gap at $name Hz', () {
      final e = engine(period: period);
      smooth(e, 20);
      final frames = [e.judged(raster: 120), ...smooth(e, 20)];
      expect(_lost(frames), closeTo(120, 20));
      expect(frames.first.part, SlowPart.raster);
    });

    test('a busy thread holds the next picture back at $name Hz', () {
      final e = engine(period: period);
      smooth(e, 20);
      e.busy(300);
      final frames = [e.judged(), ...smooth(e, 20)];
      expect(_lost(frames), closeTo(300, 20));
      expect(frames.first.part, SlowPart.busy);
    });
  }

  // A list under a finger asks for no picture on its own.
  for (final (name, period) in [('60', 16667), ('120', 8333)]) {
    test('a list dragged with no trouble loses nothing at $name Hz', () {
      for (final (every, late) in [
        (8333, 0),
        (8333, 5000),
        (16667, 9000),
        (16900, 12000),
        (4167, 3000),
      ]) {
        final e = engine(period: period);
        final frames = e.drag(
          ms: 2000,
          every: every,
          late: late,
          build: 2,
          raster: 3,
        );
        expect(_lost(frames), 0, reason: 'a touch every $every, $late late');
        expect(_moving(frames), greaterThan(900));
      }
    });

    test('a list dragged by a slow app loses its share at $name Hz', () {
      // Three refreshes for each picture: two are lost.
      final e = engine(period: period);
      final frames = e.drag(ms: 2000, build: period * 2.2 / 1000);
      expect(_lost(frames) / _moving(frames), closeTo(2 / 3, 0.05));
      expect(_moving(frames), closeTo(2000, 100));
      expect(frames.last.part, SlowPart.build);
    });

    test('a slow raster under the finger is told as such at $name Hz', () {
      final e = engine(period: period);
      final frames = e.drag(ms: 2000, raster: period * 1.9 / 1000);
      expect(_lost(frames) / _moving(frames), closeTo(1 / 2, 0.06));
      expect(frames.last.part, SlowPart.raster);
    });

    test('a thread busy half way through a drag at $name Hz', () {
      final e = engine(period: period);
      Busy? stuck;
      final frames = e.drag(
        ms: 1500,
        work: (picture) => picture == 20
            ? stuck = (start: e.now + 3000, end: e.now + 303000)
            : null,
      );
      expect(stuck, isNotNull);
      expect(_lost(frames), closeTo(300, 2 * period / 1000));
      final late = frames.reduce((a, b) => a.lost > b.lost ? a : b);
      expect(late.part, SlowPart.busy);
    });

    test('a finger that rests, or goes slowly, is not a slow app at '
        '$name Hz', () {
      for (final every in [33000, 40000, 100000, 700000]) {
        for (final share in [0.2, 0.6, 0.9]) {
          final e = engine(period: period);
          final frames = e.drag(
            ms: 3000,
            every: every,
            build: period * share / 1000,
            raster: 2,
          );
          expect(_lost(frames), 0, reason: 'every $every, $share of a refresh');
        }
      }
    });
  }

  test('a rest is not time lost', () {
    final e = engine();
    smooth(e, 10);
    e.judged(moving: false);
    e.rest(5000);
    final frames = smooth(e, 10);
    expect(_lost(frames), 0);
  });

  test('a single picture that takes long is late', () {
    final e = engine();
    e.judged(moving: false);
    e.rest(2000);
    final alone = e.judged(build: 200, moving: false);
    expect(alone.lost / 1000, closeTo(200, 34));
    expect(alone.part, SlowPart.build);
    expect(alone.moving, greaterThanOrEqualTo(alone.lost));
  });

  test('a single picture of two refreshes is not late', () {
    final e = engine();
    e.judged(moving: false);
    e.rest(2000);
    expect(e.judged(build: 20, raster: 8, moving: false).lost, 0);
  });

  test('pictures a bit too slow lose a share of the movement', () {
    final e = engine();
    smooth(e, 5);
    // 20 ms of building for every 16.7 ms of screen.
    final frames = [for (var i = 0; i < 120; i++) e.judged(build: 20)];
    final share = _lost(frames) / _moving(frames);
    expect(share, inInclusiveRange(0.15, 0.55));
  });

  test('what the SDK draws for itself is not the fault of the app', () {
    final e = engine();
    smooth(e, 10);
    final start = e.rasterFree;
    e.drawForUs(60);
    final work = OwnWork(start, start + 900)..end = e.rasterFree;
    final late = e.judged(own: [work]);
    expect(late.lost, 0);
    expect(late.own, greaterThan(0));
  });

  test('what the first picture took is not a freeze', () {
    final e = engine();
    final first = e.judged(build: 400);
    expect(first.lost, greaterThan(300000));
    expect(first.asStart.lost, 0);
    expect(first.asStart.moving, lessThan(40000));
    expect(first.asStart.shown, first.shown);
  });

  test('coming back to the app does not count the time away', () {
    final e = engine();
    smooth(e, 10);
    e.rest(60000);
    e.judge!.reset();
    expect(_lost(smooth(e, 10)), 0);
  });

  test('a picture the framework did not make is judged alone', () {
    final e = engine();
    smooth(e, 10);
    final (timing, _) = e.frame();
    expect(e.judge!.judge(timing, null).lost, 0);
  });
}
