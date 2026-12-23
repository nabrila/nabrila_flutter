import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/phone_class.dart';
import 'package:nabrila/src/replay/replay_governor.dart';

// The same cases as ReplayGovernorTest.kt and ReplayGovernorTests.swift in
// packages/nabrila-native: one rule, three languages.
void main() {
  const fine = Signals();

  /// Feeds [count] captures that take what [cost] says for the size in use,
  /// and returns the sizes they were taken at.
  List<double> run(
    ReplayGovernor governor,
    int count,
    num Function(double scale) cost,
  ) => [
    for (var i = 0; i < count; i++)
      () {
        final scale = governor.mode(fine).scale;
        governor.captured(cost(scale));
        return scale;
      }(),
  ];

  (double, int) sizeAndRate(ReplayGovernor governor) {
    final mode = governor.mode(fine);
    return (mode.scale, mode.intervalMs);
  }

  test('a phone begins where its class usually keeps up', () {
    (double, int) start(PhoneClass phone) =>
        sizeAndRate(ReplayGovernor()..begin(phone));
    expect(start(PhoneClass.high), (1, 1000));
    expect(start(PhoneClass.normal), (2 / 3, 1000));
    expect(start(PhoneClass.low), (2 / 3, 2000));
    expect(
      ReplayGovernor().mode(fine),
      const ReplayMode(2 / 3, 1000, paused: false, videoAllowed: true),
    );
  });

  test('it never records smaller than what can be read', () {
    for (final (:scale, wait: _) in ReplayGovernor.steps) {
      // The full size is 1.5x: these are 1.5x and 1x.
      expect(scale * 1.5, greaterThanOrEqualTo(1));
    }
  });

  test('fast captures reach the full size, whatever the class', () {
    for (final phone in PhoneClass.values) {
      final governor = ReplayGovernor()..begin(phone);
      run(governor, 6, (_) => 9);
      expect(sizeAndRate(governor), (1, 1000), reason: phone.name);
    }
  });

  test('slow captures step down and say so, fast ones step back up', () {
    final governor = ReplayGovernor()..begin(PhoneClass.high);
    run(governor, 12, (_) => 85);
    expect(
      governor.mode(fine),
      const ReplayMode(
        2 / 3,
        4000,
        paused: false,
        videoAllowed: true,
        why: PaceReason.slow,
        tookMs: 85,
      ),
    );
    run(governor, 20, (_) => 5);
    expect(governor.mode(fine).scale, 1);
    expect(governor.mode(fine).why, isNull);
  });

  test('a slow capture may take as much of a longer wait', () {
    // 60 ms are too many every second and not every two; 85 are, even then.
    final slow = ReplayGovernor();
    run(slow, 200, (_) => 60);
    expect(sizeAndRate(slow), (2 / 3, 2000));
    final slower = ReplayGovernor();
    run(slower, 200, (_) => 85);
    expect(sizeAndRate(slower), (2 / 3, 4000));
  });

  test('battery saver or a hot phone records the least there is', () {
    ReplayMode least(PaceReason why) =>
        ReplayMode(2 / 3, 4000, paused: false, videoAllowed: true, why: why);
    final governor = ReplayGovernor();
    expect(
      governor.mode(const Signals(powerSave: true)),
      least(PaceReason.battery),
    );
    expect(governor.mode(const Signals(thermal: 2)), least(PaceReason.heat));
    expect(sizeAndRate(governor), (2 / 3, 1000));
  });

  test('low memory or critical heat pauses', () {
    final governor = ReplayGovernor();
    final memory = governor.mode(const Signals(lowMemory: true));
    expect((memory.paused, memory.why), (true, PaceReason.memory));
    final heat = governor.mode(const Signals(thermal: 3));
    expect((heat.paused, heat.why), (true, PaceReason.heat));
  });

  test('little free disk drops the video only', () {
    final mode = ReplayGovernor().mode(
      const Signals(freeDiskBytes: 50 * 1024 * 1024),
    );
    expect((mode.videoAllowed, mode.paused, mode.why), (false, false, null));
    expect(ReplayGovernor().mode(fine).videoAllowed, isTrue);
  });

  test('the constants are the ones of the native core', () {
    expect(ReplayGovernor.slowMs, 40.0);
    expect(ReplayGovernor.minFreeDisk, 200 * 1024 * 1024);
    final governor = ReplayGovernor(baseIntervalMs: 500);
    expect(governor.mode(const Signals(thermal: 3)).intervalMs, 2000);
  });

  test('one slow capture is not a slow phone', () {
    // The first one after the app opens, and a hiccup later on.
    final governor = ReplayGovernor()..begin(PhoneClass.high);
    governor.captured(150);
    expect(governor.mode(fine).scale, 1);
    run(governor, 10, (_) => 9);
    governor.captured(2000);
    expect(governor.mode(fine).scale, 1);
  });

  test('three slow ones out of five take one step, and fast ones undo it', () {
    final governor = ReplayGovernor()..begin(PhoneClass.high);
    [9, 9, 9, 200, 9, 200].forEach(governor.captured);
    expect(sizeAndRate(governor), (1, 1000));
    governor.captured(200);
    expect(sizeAndRate(governor), (2 / 3, 1000));
    expect(governor.mode(fine).tookMs, 200);
    run(governor, 2, (_) => 9);
    expect(sizeAndRate(governor), (1, 1000));
  });

  test('a lone slow capture says nothing at any step', () {
    for (final phone in PhoneClass.values) {
      final governor = ReplayGovernor()..begin(phone);
      final before = sizeAndRate(governor);
      governor.captured(5000);
      expect(sizeAndRate(governor), before, reason: phone.name);
    }
  });

  test('a phone busy drawing the app keeps pictures that can be read', () {
    // Measured on an emulator that draws with its processor: whatever the
    // size, a capture waits for its turn (T-66).
    final governor = ReplayGovernor()..begin(PhoneClass.high);
    final took = [107, 60, 137, 89, 114, 49, 85, 97, 81, 109, 50, 90];
    for (var i = 0; i < 200; i++) {
      governor.captured(took[i % took.length]);
    }
    expect(governor.mode(fine).scale, 2 / 3);
    expect(governor.mode(fine).tookMs, inInclusiveRange(81, 114));
  });

  test('a size the phone cannot hold is tried less and less', () {
    // Fast at 1x, slow at 1.5x: going up and down all day would cost it two
    // slow captures in every five.
    final sizes = run(ReplayGovernor(), 600, (scale) => scale == 1 ? 60 : 12);
    final slow = sizes.where((scale) => scale == 1).length;
    expect(slow, inInclusiveRange(1, 60));
    final tries = [
      for (var i = 1; i < sizes.length; i++)
        if (sizes[i] == 1 && sizes[i - 1] != 1) i,
    ];
    final waits = [for (var i = 1; i < 6; i++) tries[i] - tries[i - 1]];
    expect(waits, orderedEquals([...waits]..sort()));
    expect(waits.last, greaterThan(waits.first * 4));
  });

  test('once a size holds, the doubts are gone', () {
    final governor = ReplayGovernor();
    run(governor, 60, (scale) => scale == 1 ? 60 : 12);
    expect(governor.pace!.patience, greaterThan(8));
    // The phone was busy with something else, and is not any more.
    run(governor, 60, (_) => 12);
    expect(governor.pace, const Pace(0, ReplayGovernor.leastPatience));
  });

  test('the next run begins where this one was', () {
    final slow = ReplayGovernor()..begin(PhoneClass.high);
    run(slow, 40, (_) => 60);
    expect(slow.pace!.step, 2);
    final next = ReplayGovernor()..begin(PhoneClass.high, slow.pace);
    expect(sizeAndRate(next), (2 / 3, 2000));
    expect(
      (next.mode(fine).why, next.mode(fine).tookMs),
      (PaceReason.slow, null),
    );
    // What it takes today, as soon as there are two to tell.
    run(next, 2, (_) => 55);
    expect(next.mode(fine).tookMs, 55);
  });

  test('a bad day does not last', () {
    final governor = ReplayGovernor()
      ..begin(PhoneClass.high, const Pace(3, ReplayGovernor.mostPatience));
    run(governor, 12, (_) => 9);
    expect(sizeAndRate(governor), (1, 1000));
  });

  test('what is remembered never undoes what the captures said', () {
    final governor = ReplayGovernor();
    run(governor, 4, (_) => 9);
    governor.begin(PhoneClass.low, const Pace(3, 32));
    expect(governor.mode(fine).scale, 1);
  });

  test('a phone under stress teaches nothing', () {
    final governor = ReplayGovernor();
    for (var i = 0; i < 20; i++) {
      governor.captured(3, const Signals(powerSave: true));
      governor.captured(300, const Signals(thermal: 2));
    }
    expect(governor.mode(fine).scale, 2 / 3);
    expect(governor.pace, isNull);
  });
}
