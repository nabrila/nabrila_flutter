import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/phone_class.dart';
import 'package:nabrila/src/replay/pace_log.dart';
import 'package:nabrila/src/replay/pace_store.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

import 'support/replay_rig.dart';

/// What the replay learns about the phone, and what the report says when
/// something held it back (T-66).
void main() {
  final zero = DateTime.utc(2026, 12, 23);
  DateTime at(int ms) => zero.add(Duration(milliseconds: ms));
  const free = ReplayMode(1, 1000, paused: false, videoAllowed: true);
  ReplayMode held(
    PaceReason why, {
    int every = 4000,
    bool paused = false,
    int? took,
  }) => ReplayMode(
    2 / 3,
    every,
    paused: paused,
    videoAllowed: true,
    why: why,
    tookMs: took,
  );

  group('the report says when the replay was held back', () {
    List<Map<String, Object?>>? told(
      List<(int, ReplayMode)> changes, {
      int from = 0,
      int until = 60000,
    }) {
      final log = PaceLog();
      for (final (ms, mode) in changes) {
        log.note(at(ms), mode);
      }
      return log.toJson(zero, from: at(from), until: at(until));
    }

    test('nothing to say about a phone that kept up', () {
      expect(told([]), isNull);
      expect(told([(0, free), (5000, free)]), isNull);
    });

    test('each stretch has its reason, and the open one lasts until now', () {
      expect(
        told([
          (0, free),
          (12000, held(PaceReason.heat)),
          (20000, held(PaceReason.heat, paused: true)),
          (26000, free),
          (50000, held(PaceReason.battery)),
        ]),
        [
          {
            'tMs': 12000,
            'ms': 8000,
            'why': 'heat',
            'scale': 0.67,
            'everyMs': 4000,
          },
          {'tMs': 20000, 'ms': 6000, 'why': 'heat', 'paused': true},
          {
            'tMs': 50000,
            'ms': 10000,
            'why': 'battery',
            'scale': 0.67,
            'everyMs': 4000,
          },
        ],
      );
    });

    test('a slow phone that goes down step by step is one stretch', () {
      expect(
        told([
          (1000, held(PaceReason.slow, every: 1000, took: 52)),
          (4000, held(PaceReason.slow, every: 2000, took: 61)),
          (9000, held(PaceReason.slow, every: 1000, took: 61)),
          (11000, free),
        ]),
        [
          {
            'tMs': 1000,
            'ms': 10000,
            'why': 'slow',
            'scale': 0.67,
            'everyMs': 2000,
            'tookMs': 61,
          },
        ],
      );
    });

    test('what a capture takes is told as soon as it is known', () {
      final changes = [
        (0, held(PaceReason.slow)),
        (8000, held(PaceReason.slow, took: 90)),
      ];
      expect(told(changes)!.single, containsPair('tookMs', 90));
    });

    test('only what the replay shows counts', () {
      final changes = [
        (0, held(PaceReason.memory, paused: true)),
        (3000, free),
        (4000, held(PaceReason.slow)),
      ];
      expect(told(changes, from: 6000, until: 9000), [
        {
          'tMs': 6000,
          'ms': 3000,
          'why': 'slow',
          'scale': 0.67,
          'everyMs': 4000,
        },
      ]);
    });
  });

  group('what the phone keeps up with is remembered', () {
    late Directory disk;
    setUp(() => disk = Directory.systemTemp.createTempSync('nabrila-pace'));
    tearDown(() => disk.deleteSync(recursive: true));
    File file() => File('${disk.path}/replay/pace.json');
    PaceStore store() => PaceStore(() async => disk);

    test('overlapping saves finish in order and skip repeats', () async {
      var reads = 0;
      final saving = PaceStore(() async {
        reads++;
        return disk;
      });
      await Future.wait([
        saving.save(const Pace(1, 2)),
        saving.save(const Pace(1, 2)),
        saving.save(const Pace(2, 8)),
      ]);
      expect(reads, 2);
      expect(await store().load(), const Pace(2, 8));
    });

    test('between runs', () async {
      expect(await store().load(), isNull);
      await store().save(const Pace(2, 8));
      expect(await store().load(), const Pace(2, 8));
    });

    test('a broken file or one from another version is nothing', () async {
      file().createSync(recursive: true);
      for (final text in [
        '',
        '{',
        '{"v":2,"step":1,"patience":2}',
        '{"v":1,"step":9,"patience":2}',
        '{"v":1,"step":"1","patience":2}',
      ]) {
        file().writeAsStringSync(text);
        expect(await store().load(), isNull, reason: text);
      }
    });

    test('without a folder it goes on without it', () async {
      final nowhere = PaceStore(() async => null);
      await nowhere.save(const Pace(1, 2));
      expect(await nowhere.load(), isNull);
    });

    testWidgets('it is written as the app leaves, and read as it opens', (
      tester,
    ) async {
      // Reading and writing the file takes several turns of the real world.
      Future<void> life(
        AppLifecycleState state, {
        bool Function()? done,
      }) async {
        tester.binding.handleAppLifecycleStateChanged(state);
        // A flushed write may still be waiting for its final rename after 40 ms.
        for (var i = 0; i < 200; i++) {
          await tester.pump();
          if (done?.call() ?? i >= 8) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
      }

      final boundary = GlobalKey();
      Future<ReplayRecorder> open(PhoneClass phone) async {
        final recorder = ReplayRecorder(
          codec: _Phone(phone),
          clock: () => tester.binding.clock.now(),
          paces: store(),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: const ColoredBox(color: Color(0xFF2255AA)),
          ),
        );
        recorder.attach(() => boundary.currentContext);
        await life(AppLifecycleState.resumed);
        return recorder;
      }

      final first = await open(PhoneClass.low);
      expect(first.mode.intervalMs, 2000);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => first.debugCaptureNow(() => boundary.currentContext),
        );
      }
      final learned = first.mode;
      expect(learned.intervalMs, isNot(2000));
      await life(AppLifecycleState.inactive, done: file().existsSync);
      first.detach();
      expect(file().existsSync(), isTrue);

      final second = await open(PhoneClass.low);
      expect(
        (second.mode.scale, second.mode.intervalMs),
        (learned.scale, learned.intervalMs),
      );
      second.detach();
    });
  });
}

/// A phone of the class the test wants.
class _Phone extends FakePhone {
  _Phone(this.phone);

  final PhoneClass phone;

  @override
  Future<PhoneClass?> phoneClass() async => phone;
}
