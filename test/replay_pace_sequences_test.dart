import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

import 'support/replay_rig.dart';

// When the recorder takes its pictures, against the sequences that the React
// Native SDK runs on both phones (T-70). The real recorder, on the clock of
// the test.

const int _step = 10;
const double _box = 400;

void main() {
  final file = jsonDecode(
    File('test/fixtures/pace.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final phones = (file['phones']! as Map).cast<String, int>();

  for (final raw in file['sequences']! as List) {
    final one = raw as Map<String, Object?>;
    testWidgets(one['name']! as String, (tester) async {
      tester.view
        ..physicalSize = const Size(200, _box)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final boundary = GlobalKey();
      final list = ScrollController();
      addTearDown(list.dispose);
      final strained = one['phone'] == 'strained';
      final recorder = ReplayRecorder(
        codec: FakePhone(state: Signals(powerSave: strained)),
        clock: () => tester.binding.clock.now(),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                recorder.motion.onScroll(notification);
                return false;
              },
              child: ListView.builder(
                controller: list,
                itemExtent: 40,
                itemCount: 200,
                itemBuilder: (_, i) => Text('row $i'),
              ),
            ),
          ),
        ),
      );

      /// One frame of an app that always has something new to show, and the
      /// time the engine needs to copy and encode a picture.
      Future<void> frame() async {
        tester.binding.scheduleFrame();
        await tester.pump(const Duration(milliseconds: _step));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)),
        );
      }

      recorder.attach(() => boundary.currentContext);
      addTearDown(recorder.detach);
      await tester.pump();
      // The second picture is one whose time came: nothing is left over from
      // the start, and it is the 0 of the sequence.
      for (var i = 0; recorder.frames.length < 2; i++) {
        expect(i, lessThan(1000), reason: 'the recorder never started');
        await frame();
      }
      expect(recorder.mode.intervalMs, phones[one['phone']]);
      final zero = recorder.frames[1].at;

      final until = one['untilMs']! as int;
      final taps = (one['taps'] as List? ?? []).cast<int>();
      final answers = (one['answers'] as List? ?? []).cast<int>();
      final scrolls = (one['scrolls'] as List? ?? [])
          .cast<Map<String, Object?>>();
      while (true) {
        final t = tester.binding.clock.now().difference(zero).inMilliseconds;
        if (t >= until) break;
        if (taps.contains(t)) recorder.interaction(tap: true);
        if (answers.contains(t)) recorder.answered();
        for (final scroll in scrolls.where((s) => s['fromMs'] == t)) {
          final ms = scroll['ms']! as int;
          final speed = scroll['boxesPerSecond']! as num;
          list
              .animateTo(
                list.offset + speed * ms / 1000 * _box,
                duration: Duration(milliseconds: ms),
                curve: Curves.linear,
              )
              .ignore();
        }
        await frame();
      }

      final other = (one['except'] as Map?)?['flutter'] as Map?;
      final expected = ((other ?? one)['pictures']! as List).cast<int>();
      final slack = (one['slackMs'] as Map?)?['flutter'] as int? ?? _step;
      final taken = [
        for (final picture in recorder.frames.skip(2))
          if (picture.at.difference(zero).inMilliseconds <= until)
            picture.at.difference(zero).inMilliseconds,
      ];
      expect(taken, [
        for (final ms in expected) closeTo(ms, slack),
      ], reason: 'took $taken');
      recorder.detach();
    });
  }
}
