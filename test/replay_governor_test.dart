import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/phone_class.dart';
import 'package:nabrila/src/replay/replay_governor.dart';

// Flutter-specific checks complement the replayGovernor sequences in parity.json.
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

  test('the constants are the ones of the native core', () {
    expect(ReplayGovernor.slowMs, 40.0);
    expect(ReplayGovernor.minFreeDisk, 200 * 1024 * 1024);
    final governor = ReplayGovernor(baseIntervalMs: 500);
    expect(governor.mode(const Signals(thermal: 3)).intervalMs, 2000);
  });

  test('a lone slow capture says nothing at any step', () {
    for (final phone in PhoneClass.values) {
      final governor = ReplayGovernor()..begin(phone);
      final before = sizeAndRate(governor);
      governor.captured(5000);
      expect(sizeAndRate(governor), before, reason: phone.name);
    }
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
