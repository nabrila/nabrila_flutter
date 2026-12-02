import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/jitter.dart';
import 'package:nabrila/src/outbox.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/open_envelope.dart';

// T-52 (Dart side): the adaptive replay, the outbox byte cap and the jitter
// of the retry waits. T-54: what is not urgent waits for the first frame.

/// A phone that says what the test wants.
class _PhoneCodec extends ReplayCodec {
  _PhoneCodec(this.signalsNow);

  Signals signalsNow;

  @override
  Future<Signals> signals() async => signalsNow;
}

/// A `Random` that always answers [value].
class _Fixed implements Random {
  _Fixed(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  int nextInt(int max) => 0;

  @override
  bool nextBool() => false;
}

Widget _app(GlobalKey boundary) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(body: Container(color: const Color(0xFFFF0000))),
  ),
);

SealedReport _sealed(int size) =>
    SealedReport(envelope: Uint8List(size), key: Uint8List(32));

void main() {
  group('the replay follows the phone', () {
    Future<ReplayRecorder> recorderOn(
      WidgetTester tester,
      GlobalKey boundary,
      Signals signals,
    ) async {
      await tester.pumpWidget(_app(boundary));
      final recorder = ReplayRecorder(
        options: const NabrilaReplay(maxSide: 4000),
        codec: _PhoneCodec(signals),
      );
      await tester.runAsync(recorder.readSignals);
      return recorder;
    }

    testWidgets('battery saver: half the size, half the rate', (tester) async {
      final fine = GlobalKey();
      final normal = await recorderOn(tester, fine, const Signals());
      // Checked before the capture: the capture's own time may step the
      // scale down on a slow machine (a CI runner), which is not this test.
      expect(normal.mode.scale, 1.0);
      await tester.runAsync(
        () => normal.debugCaptureNow(() => fine.currentContext),
      );

      final saver = GlobalKey();
      final slow = await recorderOn(
        tester,
        saver,
        const Signals(powerSave: true),
      );
      expect(slow.mode.scale, 0.5);
      expect(slow.mode.intervalMs, 2000);
      await tester.runAsync(
        () => slow.debugCaptureNow(() => saver.currentContext),
      );
      expect(
        slow.frames.single.width,
        closeTo(normal.frames.single.width * 0.5, 1),
      );
    });

    testWidgets('a degraded phone gets no bursts after a tap', (tester) async {
      final now = DateTime(2026);
      final boundary = GlobalKey();
      final hot = await recorderOn(tester, boundary, const Signals(thermal: 2));
      final fine = ReplayRecorder(clock: () => now);
      // Only the recorder's running flag matters here.
      await tester.runAsync(
        () => hot.debugCaptureNow(() => boundary.currentContext),
      );
      fine.attach(() => boundary.currentContext);
      fine.interaction();
      hot.interaction();
      expect(fine.debugWaitAt(now), burstInterval);
      expect(hot.debugWaitAt(now), const Duration(seconds: 2));
      fine.detach();
    });

    testWidgets('low memory or critical heat pauses it', (tester) async {
      final a = await recorderOn(
        tester,
        GlobalKey(),
        const Signals(lowMemory: true),
      );
      expect(a.mode.paused, isTrue);
      final b = await recorderOn(
        tester,
        GlobalKey(),
        const Signals(thermal: 3),
      );
      expect(b.mode.paused, isTrue);
      final c = await recorderOn(tester, GlobalKey(), const Signals());
      expect(c.mode.paused, isFalse);
    });

    testWidgets('little disk: the report goes without a video', (tester) async {
      final boundary = GlobalKey();
      final recorder = await recorderOn(
        tester,
        boundary,
        const Signals(freeDiskBytes: 10 * 1024 * 1024),
      );
      await tester.runAsync(() async {
        await recorder.debugCaptureNow(() => boundary.currentContext);
        await recorder.debugCaptureNow(
          () => boundary.currentContext,
          keep: true,
        );
      });
      expect(recorder.frames, hasLength(2));
      expect(recorder.videoAllowed, isFalse);
      final origin = DateTime.utc(2026, 12, 2);
      expect(recorder.takeFor(origin), isNull);

      final sealed = await tester.runAsync(
        () => sealReport(
          manifest: {'schemaVersion': 1},
          png: null,
          replay: recorder.takeFor(origin),
        ),
      );
      final opened = await tester.runAsync(
        () => openEnvelope(sealed!.envelope, sealed.key),
      );
      expect(opened!.manifest.containsKey('replay'), isFalse);
    });

    testWidgets('enough disk: the frames go with the report', (tester) async {
      final boundary = GlobalKey();
      final recorder = await recorderOn(
        tester,
        boundary,
        const Signals(freeDiskBytes: 5 * 1024 * 1024 * 1024),
      );
      await tester.runAsync(() async {
        await recorder.debugCaptureNow(() => boundary.currentContext);
        await recorder.debugCaptureNow(
          () => boundary.currentContext,
          keep: true,
        );
      });
      expect(recorder.takeFor(DateTime.utc(2026, 12, 2)), isNotNull);
    });
  });

  group('the outbox weighs what waits', () {
    late Directory dir;
    var now = DateTime.utc(2026, 12, 2, 12);
    setUp(() {
      dir = Directory.systemTemp.createTempSync('nabrila-bytes-test');
      now = DateTime.utc(2026, 12, 2, 12);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<ReportOutbox> outbox({int? maxBytes}) async => ReportOutbox(
      dir,
      clock: () => now = now.add(const Duration(seconds: 1)),
      maxBytes: maxBytes ?? ReportOutbox.defaultMaxBytes,
    );

    test('the byte cap is 10 MiB and the count cap stays at 10', () {
      expect(ReportOutbox.defaultMaxBytes, 10 * 1024 * 1024);
      expect(ReportOutbox.maxReports, 10);
    });

    test('the oldest envelopes go first when the weight is over', () async {
      final box = await outbox(maxBytes: 3000);
      for (var i = 0; i < 3; i++) {
        await box.add(_sealed(1500), appKey: 'nbr_x', endpoint: 'https://x');
      }
      final waiting = await box.pending();
      expect(waiting, hasLength(2));
      final bytes = [
        for (final r in waiting) File('${dir.path}/${r.name}.nbr').lengthSync(),
      ];
      expect(bytes.fold<int>(0, (a, b) => a + b), lessThanOrEqualTo(3000));
    });

    test('the newest report is never dropped for its weight', () async {
      final box = await outbox(maxBytes: 1000);
      await box.add(_sealed(500), appKey: 'nbr_x', endpoint: 'https://x');
      await box.add(_sealed(5000), appKey: 'nbr_x', endpoint: 'https://x');
      final waiting = await box.pending();
      expect(waiting, hasLength(1));
      expect(File('${dir.path}/${waiting.single.name}.nbr').lengthSync(), 5000);
    });

    test('under the cap nothing is dropped', () async {
      final box = await outbox(maxBytes: 10000);
      for (var i = 0; i < 4; i++) {
        await box.add(_sealed(1500), appKey: 'nbr_x', endpoint: 'https://x');
      }
      expect(await box.pending(), hasLength(4));
    });
  });

  group('the retry waits have jitter', () {
    test('plus or minus 20 %', () {
      const base = Duration(seconds: 10);
      expect(withJitter(base, _Fixed(0)), const Duration(seconds: 8));
      expect(withJitter(base, _Fixed(0.5)), base);
      expect(withJitter(base, _Fixed(1)), const Duration(seconds: 12));
    });

    test('a real random stays inside the band', () {
      final random = Random(7);
      for (var i = 0; i < 200; i++) {
        final wait = withJitter(const Duration(seconds: 30), random);
        expect(wait.inMilliseconds, inInclusiveRange(24000, 36000));
      }
    });

    test('the quick retries of a send are jittered', () async {
      final slept = <Duration>[];
      final dir = Directory.systemTemp.createTempSync('nabrila-jitter-test');
      addTearDown(() => dir.deleteSync(recursive: true));
      Future<List<Duration>> run(double draw) async {
        slept.clear();
        final delivery = ReportDelivery(
          client: MockClient((_) async => throw const SocketException('down')),
          endpoint: 'https://x.test',
          appKey: 'nbr_x',
          storageDir: () async => dir,
          sleep: (d) async => slept.add(d),
          random: _Fixed(draw),
        );
        final sealed = _sealed(16);
        await delivery.deliver(sealed, await delivery.keep(sealed));
        delivery.dispose();
        return [...slept];
      }

      expect(await run(0), [
        const Duration(milliseconds: 800),
        const Duration(milliseconds: 2400),
      ]);
      expect(await run(1), [
        const Duration(milliseconds: 1200),
        const Duration(milliseconds: 3600),
      ]);
    });

    test(
      'the backoff after a failed attempt is jittered and injectable',
      () async {
        final dir = Directory.systemTemp.createTempSync('nabrila-backoff-test');
        addTearDown(() => dir.deleteSync(recursive: true));
        final now = DateTime.utc(2026, 12, 2, 12);
        Future<Duration> waitFor(double draw) async {
          final box = ReportOutbox(dir, clock: () => now, random: _Fixed(draw));
          final report = await box.add(
            _sealed(8),
            appKey: 'nbr_x',
            endpoint: 'https://x',
          );
          await report.failed();
          final wait = report.nextAt.difference(now);
          await report.remove();
          return wait;
        }

        // The first wait is 30 s, give or take 20 %.
        expect(await waitFor(0), const Duration(seconds: 24));
        expect(await waitFor(1), const Duration(seconds: 36));
      },
    );
  });

  group('the start waits for the first frame', () {
    testWidgets('no config, no drain and no replay before it', (tester) async {
      final asked = <String>[];
      var askedBeforeFirstFrame = -1;
      final dir = Directory.systemTemp.createTempSync('nabrila-start-test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((request) async {
          asked.add(request.url.path);
          return http.Response('{}', 200);
        }),
      )..replay = ReplayRecorder();
      Nabrila.debugSetRuntime(runtime);
      addTearDown(() => Nabrila.debugSetRuntime(null));
      addTearDown(runtime.delivery.dispose);

      await tester.pumpWidget(
        NabrilaScope(
          child: Builder(
            builder: (context) {
              // The app's first build, in the first frame.
              askedBeforeFirstFrame = asked.length;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(askedBeforeFirstFrame, 0);
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && asked.isEmpty; i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(asked, contains('/api/v1/config'));
    });
  });
}
