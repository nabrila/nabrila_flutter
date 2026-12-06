// ignore_for_file: implementation_imports
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

// An app that does nothing does not wake the recorder, and the frame that
// follows the rest is asked for on the same beat of its 100 ms check as if the
// check had never slept.

void main() {
  late GlobalKey key;
  late ReplayRecorder recorder;
  late int wakeups;

  Future<void> start(WidgetTester tester) async {
    key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: const MaterialApp(home: Scaffold(body: Text('still'))),
      ),
    );
    // Its time is the test's: the beat of the check is read off it.
    recorder = ReplayRecorder(clock: () => tester.binding.clock.now());
    wakeups = 0;
    await runZoned(
      () async {
        recorder.attach(() => key.currentContext);
        await tester.pump();
      },
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, period, f) =>
            parent.createPeriodicTimer(zone, period, (t) {
              if (period <= tickInterval) wakeups++;
              f(t);
            }),
        createTimer: (self, parent, zone, duration, f) =>
            parent.createTimer(zone, duration, () {
              if (duration <= tickInterval) wakeups++;
              f();
            }),
      ),
    );
  }

  /// The first capture and everything it leaves to settle.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  /// Milliseconds until the recorder asks for a frame to copy, or null.
  Future<int?> untilAsked(WidgetTester tester, {int limit = 400}) async {
    for (var waited = 0; waited <= limit; waited++) {
      if (tester.binding.hasScheduledFrame) return waited;
      await tester.binding.delayed(const Duration(milliseconds: 1));
    }
    return null;
  }

  testWidgets('a still app does not wake the recorder', (tester) async {
    await start(tester);
    await settle(tester);
    await tester.binding.delayed(const Duration(seconds: 3));
    wakeups = 0;
    await tester.binding.delayed(const Duration(seconds: 10));
    expect(wakeups, 0);
    recorder.detach();
  });

  testWidgets('the frame after a rest comes on the beat it always had', (
    tester,
  ) async {
    await start(tester);
    await settle(tester);
    for (final phase in [0, 1, 40, 99]) {
      await tester.binding.delayed(Duration(milliseconds: 3000 + phase));
      // A frame is painted: the recorder is told.
      tester.binding.scheduleFrame();
      await tester.pump();
      final asked = await untilAsked(tester);
      expect(asked, isNotNull, reason: 'phase $phase');
      // With the check running all along, the next beat is this far.
      expect(asked, lessThanOrEqualTo(100 - phase), reason: 'phase $phase');
      await tester.pump();
      await settle(tester);
    }
    recorder.detach();
  });

  testWidgets('a tap after a rest asks for its frame right away', (
    tester,
  ) async {
    await start(tester);
    await settle(tester);
    await tester.binding.delayed(const Duration(seconds: 5));
    recorder.interaction(tap: true);
    expect(tester.binding.hasScheduledFrame, isTrue);
    recorder.detach();
  });

  testWidgets('a tap too soon after a frame is retried on the next beat', (
    tester,
  ) async {
    await start(tester);
    await settle(tester);
    await tester.binding.delayed(const Duration(seconds: 5));
    final before = recorder.frames.length;
    recorder.interaction(tap: true);
    // The frame is copied after the next paint and encoded off the clock.
    for (var i = 0; i < 5 && recorder.frames.length == before; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    expect(recorder.frames, hasLength(before + 1));
    // Same instant as the frame just taken: too soon for another one.
    recorder.interaction(tap: true);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(await untilAsked(tester, limit: 250), lessThanOrEqualTo(100));
    recorder.detach();
  });
}
