import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/replay/replay_governor.dart';

// The same cases as ReplayGovernorTest.kt and ReplayGovernorTests.swift in
// packages/nabrila-native: one rule, three languages.
void main() {
  test('a fine phone records at full size every second', () {
    final mode = ReplayGovernor().mode(const Signals());
    expect(
      mode,
      const ReplayMode(1.0, 1000, paused: false, videoAllowed: true),
    );
  });

  test('slow captures step down and fast ones step back up', () {
    final governor = ReplayGovernor();
    for (var i = 0; i < 3; i++) {
      governor.captured(80);
    }
    expect(governor.mode(const Signals()).scale, 0.5);
    expect(governor.mode(const Signals()).intervalMs, 2000);
    for (var i = 0; i < 20; i++) {
      governor.captured(5);
    }
    expect(governor.mode(const Signals()).scale, 1.0);
  });

  test('battery saver or a hot phone halves size and rate', () {
    final governor = ReplayGovernor();
    const half = ReplayMode(0.5, 2000, paused: false, videoAllowed: true);
    expect(governor.mode(const Signals(powerSave: true)), half);
    expect(governor.mode(const Signals(thermal: 2)), half);
  });

  test('low memory or critical heat pauses', () {
    final governor = ReplayGovernor();
    expect(governor.mode(const Signals(lowMemory: true)).paused, isTrue);
    expect(governor.mode(const Signals(thermal: 3)).paused, isTrue);
  });

  test('little free disk drops the video only', () {
    final mode = ReplayGovernor().mode(
      const Signals(freeDiskBytes: 50 * 1024 * 1024),
    );
    expect(mode.videoAllowed, isFalse);
    expect(mode.paused, isFalse);
    expect(ReplayGovernor().mode(const Signals()).videoAllowed, isTrue);
  });

  test('the constants are the ones of the native core', () {
    expect(ReplayGovernor.slowMs, 40.0);
    expect(ReplayGovernor.minFreeDisk, 200 * 1024 * 1024);
    final governor = ReplayGovernor(baseIntervalMs: 500);
    expect(governor.mode(const Signals(thermal: 3)).intervalMs, 1000);
  });

  test('one slow capture is not enough to step down twice', () {
    final governor = ReplayGovernor()..captured(100);
    expect(governor.mode(const Signals()).scale, 0.75);
  });
}
