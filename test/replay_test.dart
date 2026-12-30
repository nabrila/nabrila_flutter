import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_masks.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

import 'support/open_envelope.dart';

const _red = Color(0xFFFF0000);

/// A page with a mask, a text field and three hidden fields, under a route
/// that was pushed over another page with its own text field.
Widget _app(GlobalKey boundary) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    home: const Scaffold(body: TextField()),
    routes: {
      '/top': (_) => Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 40),
            const NabrilaMask(
              child: SizedBox(width: 120, height: 30, child: Text('4242')),
            ),
            const SizedBox(height: 20),
            const SizedBox(width: 200, child: TextField()),
            const Opacity(opacity: 0, child: TextField()),
            const Offstage(child: TextField()),
            const Visibility(visible: false, child: TextField()),
            Container(width: 60, height: 60, color: _red),
          ],
        ),
      ),
    },
  ),
);

Future<void> _pushTop(WidgetTester tester, GlobalKey boundary) async {
  await tester.pumpWidget(_app(boundary));
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  navigator.pushNamed('/top');
  await tester.pumpAndSettle();
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData();
  frame.image.dispose();
  return data!.buffer.asUint8List();
}

Color _pixel(Uint8List rgba, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
}

void main() {
  testWidgets('masks the mask and the visible text field only', (tester) async {
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final element = boundary.currentContext! as Element;
    final box = element.findRenderObject()! as RenderBox;

    final scan = scanMasks(element, box);

    expect(scan.frozen, isFalse);
    // The bar over '4242' (inside the NabrilaMask, not the whole box) and
    // none for the empty fields; the hidden ones and the field of the page
    // behind the current route add nothing.
    expect(scan.shapes, hasLength(1));
    final mask = tester.getRect(find.byType(NabrilaMask));
    expect(mask.contains(scan.shapes.single.rect.center), isTrue);
    expect(scan.shapes.single.rect.width, lessThan(mask.width));
  });

  testWidgets('maskAllText and maskAllImages cover every text and image', (
    tester,
  ) async {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              Text('Ana Quispe'),
              SizedBox(width: 40, height: 40, child: RawImage()),
            ],
          ),
        ),
      ),
    );
    final element = boundary.currentContext! as Element;
    final box = element.findRenderObject()! as RenderBox;

    expect(scanMasks(element, box).shapes, isEmpty);
    expect(scanMasks(element, box, maskText: true).shapes, hasLength(1));
    expect(
      scanMasks(element, box, maskText: true, maskImages: true).shapes,
      hasLength(2),
    );
  });

  testWidgets('a frame covers masked pixels and keeps the rest', (
    tester,
  ) async {
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final recorder = ReplayRecorder(
      options: const NabrilaReplay(maxSide: 4000),
    );

    await tester.runAsync(
      () => recorder.debugCaptureNow(() => boundary.currentContext),
    );

    expect(recorder.frames, hasLength(1));
    final frame = recorder.frames.single;
    // No native encoder under flutter_test: the frame falls back to PNG.
    expect(frame.format, 'png');
    final pixels = (await tester.runAsync(() => _rgba(frame.bytes)))!;
    final width = frame.width;
    final ratio = width / tester.getSize(find.byKey(boundary)).width;
    Offset scaled(Offset o) => o * ratio;

    // Where the text was there is a softened bar, not the glyph's color.
    final text = scaled(tester.getCenter(find.text('4242')));
    final covered = _pixel(pixels, width, text.dx.round(), text.dy.round());
    expect(covered.a, 1);
    expect(covered.r, greaterThan(0.2));
    final red = scaled(tester.getCenter(find.byType(Container).last));
    expect(_pixel(pixels, width, red.dx.round(), red.dy.round()), _red);
    expect(recorder.stats.syncMicros, hasLength(1));
  });

  test('frames that fit the budget are the newest ones', () {
    ReplayFrame f(int ms, int size) => ReplayFrame(
      at: DateTime(2026, 1, 1).add(Duration(milliseconds: ms)),
      bytes: Uint8List(size),
      width: 1,
      height: 1,
    );
    final kept = framesWithin([f(0, 50), f(1000, 40), f(2000, 30)], 75);
    expect(kept.map((e) => e.bytes.length), [40, 30]);
  });

  test(
    'a large manifest only drops the replay, never the screenshot',
    () async {
      final random = Random(42);
      final text = base64Encode(
        List.generate(130000, (_) => random.nextInt(256)),
      );
      final at = DateTime.utc(2026);
      final sealed = await sealReport(
        manifest: {'schemaVersion': 1, 'note': text},
        png: Uint8List.fromList([7]),
        replay: ReplayTake(
          frames: [
            ReplayFrame(
              at: at,
              bytes: Uint8List(maxEnvelopeBytes - replayReserveBytes - 1),
              format: 'png',
              width: 412,
              height: 915,
            ),
          ],
          origin: at,
        ),
      );
      final opened = await openEnvelope(sealed.envelope, sealed.key);
      expect(opened.manifest, {'schemaVersion': 1, 'note': text});
      expect(opened.png, [7]);
    },
  );

  test('without the native encoder the report carries single frames', () async {
    final origin = DateTime.utc(2026, 11, 26, 14);
    final screenshot = Uint8List.fromList(List.filled(10, 7));
    final frames = [
      ReplayFrame(
        at: origin.subtract(const Duration(seconds: 2)),
        bytes: Uint8List.fromList(List.filled(5, 1)),
        format: 'png',
        width: 412,
        height: 915,
      ),
      ReplayFrame(
        at: origin.add(const Duration(milliseconds: 1500)),
        bytes: Uint8List.fromList(List.filled(6, 2)),
        format: 'png',
        width: 412,
        height: 915,
      ),
    ];
    final sealed = await sealReport(
      manifest: {'schemaVersion': 1, 'events': <Object>[]},
      png: screenshot,
      replay: ReplayTake(frames: frames, origin: origin),
    );

    final opened = await openEnvelope(sealed.envelope, sealed.key);
    final manifest = opened.manifest;
    expect(manifest['screenshotBytes'], 10);
    final replay = manifest['replay']! as Map<String, Object?>;
    expect(replay['format'], 'images');
    final meta = (replay['frames']! as List).cast<Map<String, Object?>>();
    // Negative offsets before event origin are clamped to 0 so the viewer never drops frames.
    expect(meta.map((m) => m['tMs']), [0, 1500]);
    expect(meta.map((m) => m['bytes']), [5, 6]);
    final rest = opened.png!;
    expect(rest.sublist(0, 10), screenshot);
    expect(rest.sublist(10, 15), List.filled(5, 1));
    expect(rest.sublist(15), List.filled(6, 2));
  });

  test('with the native encoder the report carries one video', () async {
    final origin = DateTime.utc(2026, 11, 26, 14);
    final codec = _FakeCodec();
    ReplayFrame jpeg(int ms, int fill) => ReplayFrame(
      at: origin.add(Duration(milliseconds: ms)),
      bytes: Uint8List.fromList(List.filled(4, fill)),
      width: 390,
      height: 844,
    );
    final sealed = await sealReport(
      manifest: {'schemaVersion': 1, 'events': <Object>[]},
      png: Uint8List.fromList(List.filled(10, 7)),
      replay: ReplayTake(
        frames: [jpeg(-3000, 1), jpeg(-1800, 2), jpeg(-400, 3)],
        origin: origin,
        codec: codec,
        cost: {'frames': 3, 'failures': 0},
      ),
    );

    // The 1.4 s pause is shortened to 1.5 s at most: it stays as it is.
    expect(codec.times, [0, 1200, 2600]);
    final opened = await openEnvelope(sealed.envelope, sealed.key);
    final replay = opened.manifest['replay']! as Map<String, Object?>;
    expect(replay['format'], 'mp4');
    expect(replay['bytes'], 3);
    final meta = (replay['frames']! as List).cast<Map<String, Object?>>();
    // Negative offsets before event origin are clamped to 0; video vMs preserves real spacing.
    expect(meta.map((m) => m['tMs']), [0, 0, 0]);
    expect(meta.map((m) => m['vMs']), [0, 1200, 2600]);
    expect(opened.png!.sublist(10), [9, 9, 9]);
    // What recording cost the phone travels with the replay.
    expect(replay['cost'], {'frames': 3, 'failures': 0});
  });

  test('the cost of recording is measured over the last frames only', () {
    final stats = ReplayStats();
    for (var i = 1; i <= ReplayStats.window + 10; i++) {
      stats.record(syncMicros: i, totalMicros: i * 10, bytes: i * 100);
    }
    final json = stats.toJson();
    expect(json['frames'], ReplayStats.window);
    final sync = json['syncMicros']! as Map<String, int>;
    expect(sync['max'], ReplayStats.window + 10);
    expect(stats.syncMicros.first, 11, reason: 'the oldest ones went first');
  });

  testWidgets('a tap keeps a frame even when the screen did not change', (
    tester,
  ) async {
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final recorder = ReplayRecorder(codec: _PowerSavingCodec());

    await tester.runAsync(() async {
      // Keep the same scale even if a capture runs slowly on this machine.
      await recorder.readSignals();
      await recorder.debugCaptureNow(() => boundary.currentContext);
      // The same screen again is dropped: it would only repeat a picture.
      await recorder.debugCaptureNow(() => boundary.currentContext);
    });
    expect(recorder.frames, hasLength(1));

    await tester.runAsync(
      () => recorder.debugCaptureNow(() => boundary.currentContext, keep: true),
    );
    expect(recorder.frames, hasLength(2));
    expect(
      identical(recorder.frames.first.bytes, recorder.frames.last.bytes),
      isTrue,
      reason: 'the kept copy shares the bytes it repeats',
    );
  });

  testWidgets('frames come closer together right after a person acts', (
    tester,
  ) async {
    var now = DateTime(2026);
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final recorder = ReplayRecorder(clock: () => now);
    await tester.runAsync(
      () => recorder.debugCaptureNow(() => boundary.currentContext),
    );

    expect(recorder.debugWaitAt(now), const Duration(seconds: 1));
    recorder.interaction();
    expect(recorder.debugWaitAt(now), burstInterval);
    now = now.add(burstLength);
    expect(recorder.debugWaitAt(now), const Duration(seconds: 1));

    // An app that asks for fewer frames keeps its interval in a burst too.
    final sparse = ReplayRecorder(
      options: const NabrilaReplay(frameInterval: Duration(milliseconds: 300)),
      clock: () => now,
    );
    await tester.runAsync(
      () => sparse.debugCaptureNow(() => boundary.currentContext),
    );
    sparse.interaction();
    expect(sparse.debugWaitAt(now), const Duration(milliseconds: 300));
  });

  testWidgets('a tap asks for a frame right away', (tester) async {
    var now = DateTime(2026);
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final recorder = ReplayRecorder(clock: () => now);
    await tester.runAsync(
      () => recorder.debugCaptureNow(() => boundary.currentContext),
    );

    // Long before the next frame would be due, and nothing changed.
    now = now.add(const Duration(milliseconds: 150));
    recorder.interaction(tap: true);
    // The frame is copied after the next paint and encoded off the clock.
    for (var i = 0; i < 5 && recorder.frames.length < 2; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    expect(recorder.frames, hasLength(2));
    expect(
      recorder.frames.last.at.difference(recorder.frames.first.at),
      const Duration(milliseconds: 150),
    );
  });

  testWidgets('frames are spaced from the check that asked for them', (
    tester,
  ) async {
    var now = DateTime(2026);
    final boundary = GlobalKey();
    await _pushTop(tester, boundary);
    final recorder = ReplayRecorder(clock: () => now);
    await tester.runAsync(
      () => recorder.debugCaptureNow(() => boundary.currentContext),
    );
    Future<void> settle(int frames) async {
      for (var i = 0; i < 5 && recorder.frames.length < frames; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
    }

    final asked = now.add(const Duration(milliseconds: 150));
    now = asked;
    recorder.interaction(tap: true);
    // The capture runs a little after the check that asked for it.
    now = asked.add(const Duration(milliseconds: 20));
    await settle(2);
    expect(recorder.frames, hasLength(2));

    // A gap after the check, not after the capture: the next tap is on time.
    now = asked.add(minFrameGap);
    recorder.interaction(tap: true);
    await settle(3);
    expect(recorder.frames, hasLength(3));
  });

  test('idle pauses are shortened in the video, not in the report', () {
    final t0 = DateTime(2026);
    ReplayFrame at(int ms) => ReplayFrame(
      at: t0.add(Duration(milliseconds: ms)),
      bytes: Uint8List(1),
      width: 1,
      height: 1,
    );
    expect(videoTimes([at(0), at(1000), at(41000), at(42200)]), [
      0,
      1000,
      2500,
      3700,
    ]);
  });

  test('a burst of pictures gets the bits each one needs', () async {
    expect(videoBitrate([0, 1000, 2000, 3000]), 48000);
    // Sparse ones never go under the least.
    expect(videoBitrate([0, 1500, 3000]), minVideoBitrate);
    expect(videoBitrate(const []), minVideoBitrate);

    final codec = _FakeCodec();
    final at = DateTime.utc(2026);
    await ReplayTake(
      origin: at,
      codec: codec,
      frames: [
        for (var i = 0; i < 5; i++)
          ReplayFrame(
            at: at.add(Duration(milliseconds: i * 200)),
            bytes: Uint8List(9),
            width: 400,
            height: 800,
          ),
      ],
    ).video();
    // Five pictures of 6000 bytes in 1.8 s.
    expect(codec.bitrate, 133333);
  });

  test('a video heavier than its frames is replaced by the frames', () async {
    final origin = DateTime.utc(2026, 11, 26, 14);
    final frames = [
      for (var i = 0; i < 3; i++)
        ReplayFrame(
          at: origin.add(Duration(seconds: i)),
          bytes: Uint8List(100),
          width: 390,
          height: 844,
        ),
    ];
    final sealed = await sealReport(
      manifest: {'schemaVersion': 1},
      png: null,
      replay: ReplayTake(
        frames: frames,
        origin: origin,
        codec: _FakeCodec(bytesPerFrame: 150),
      ),
    );

    final opened = await openEnvelope(sealed.envelope, sealed.key);
    final replay = opened.manifest['replay']! as Map<String, Object?>;
    expect(replay['format'], 'images');
    expect((replay['frames']! as List), hasLength(3));
  });

  group('the video keeps frames of the governors other scales', () {
    final origin = DateTime.utc(2026, 11, 26, 14);
    ReplayFrame frame(int s, int w, int h) => ReplayFrame(
      at: origin.add(Duration(seconds: s)),
      bytes: Uint8List(4),
      width: w,
      height: h,
    );

    test('a smaller scale joins the run and sets the video size', () async {
      final codec = _FakeCodec();
      final take = ReplayTake(
        frames: [
          frame(0, 390, 844),
          frame(1, 390, 844),
          frame(2, 292, 633),
          frame(3, 292, 633),
          frame(4, 390, 844),
        ],
        origin: origin,
        codec: codec,
      );
      final video = (await take.video())!;
      expect(video.frames, hasLength(5));
      expect([codec.width, codec.height], [390, 844]);
      expect([video.width, video.height], [390, 844]);
    });

    test('a rotation still starts over', () async {
      final codec = _FakeCodec();
      final take = ReplayTake(
        frames: [
          frame(0, 844, 390),
          frame(1, 633, 292),
          frame(2, 292, 633),
          frame(3, 390, 844),
        ],
        origin: origin,
        codec: codec,
      );
      final video = (await take.video())!;
      expect(video.frames, hasLength(2));
      expect([codec.width, codec.height], [390, 844]);
    });

    test('another aspect ratio starts over', () async {
      final take = ReplayTake(
        frames: [frame(0, 400, 800), frame(1, 390, 844), frame(2, 292, 633)],
        origin: origin,
        codec: _FakeCodec(),
      );
      expect((await take.video())!.frames, hasLength(2));
    });
  });

  test('a video over the budget keeps the newest half', () async {
    final origin = DateTime.utc(2026, 11, 26, 14);
    final codec = _FakeCodec(bytesPerFrame: 600000);
    final frames = [
      for (var i = 0; i < 8; i++)
        ReplayFrame(
          at: origin.add(Duration(seconds: i)),
          bytes: Uint8List(700000),
          width: 390,
          height: 844,
        ),
    ];
    final take = ReplayTake(frames: frames, origin: origin, codec: codec);
    final sealed = await sealReport(
      manifest: {'schemaVersion': 1},
      png: null,
      replay: take,
    );

    final opened = await openEnvelope(sealed.envelope, sealed.key);
    final replay = opened.manifest['replay']! as Map<String, Object?>;
    // 8 frames are 4.8 MB and 4 are 2.4 MB: only the newest 2 fit.
    expect((replay['frames']! as List), hasLength(2));
    expect(replay['format'], 'mp4');
  });

  group('the video made before the send', () {
    final origin = DateTime.utc(2026, 11, 26, 14);
    ReplayTake take(ReplayCodec codec) => ReplayTake(
      origin: origin,
      codec: codec,
      frames: [
        for (var i = 0; i < 8; i++)
          ReplayFrame(
            at: origin.add(Duration(seconds: i)),
            bytes: Uint8List(300000),
            width: 390,
            height: 844,
          ),
      ],
    );

    test('is made shorter when the drawings leave less room', () async {
      final codec = _FakeCodec(bytesPerFrame: 250000);
      final replay = take(codec);
      expect((await replay.fitting(replayBudget(900000)))!.frames.length, 4);
      expect(codec.asked, [8, 4]);
      final sealed = await sealReport(
        manifest: {'schemaVersion': 1},
        png: Uint8List(1200000),
        replay: replay,
      );
      expect(sealed.envelope.length, lessThanOrEqualTo(maxEnvelopeBytes));
      final opened = await openEnvelope(sealed.envelope, sealed.key);
      final meta = opened.manifest['replay']! as Map<String, Object?>;
      expect(meta['format'], 'mp4');
      expect(meta['frames'], hasLength(2));
      expect(codec.asked, [8, 4, 2]);
    });

    test('is the whole one again when they leave more', () async {
      final codec = _FakeCodec(bytesPerFrame: 150000);
      final replay = take(codec);
      expect((await replay.fitting(replayBudget(1200000)))!.frames.length, 4);
      expect((await replay.fitting(replayBudget(300000)))!.frames.length, 8);
      expect(codec.asked, [8, 4]);
    });

    testWidgets('gives up on an encoder that hangs, and tries it again', (
      tester,
    ) async {
      final codec = _FakeCodec(bytesPerFrame: 250000, hangsUnder: 8);
      final replay = take(codec);
      final early = replay.fitting(replayBudget(900000));
      final sent = replay.fitting(replayBudget(900000));
      await tester.pump();
      expect(codec.asked, [8, 4], reason: 'both wait for the same one');
      await tester.pump(videoTimeout);
      expect(await early, isNull);
      expect(await sent, isNull);
      unawaited(replay.fitting(replayBudget(900000)));
      await tester.pump(videoTimeout);
      expect(codec.asked, [8, 4, 4]);
    });
  });
}

class _PowerSavingCodec extends ReplayCodec {
  @override
  Future<Signals> signals() async => const Signals(powerSave: true);
}

class _FakeCodec extends ReplayCodec {
  _FakeCodec({this.bytesPerFrame, this.hangsUnder = 0});

  final int? bytesPerFrame;

  /// A video of fewer pictures than these never ends.
  final int hangsUnder;

  /// How many pictures each video asked for had.
  final List<int> asked = [];
  List<int>? times;
  int? width;
  int? height;
  int? bitrate;

  @override
  Future<Uint8List?> video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height, {
    int bitrate = 0,
    double quality = 0,
  }) async {
    this.times = times;
    this.width = width;
    this.height = height;
    this.bitrate = bitrate;
    asked.add(frames.length);
    if (frames.length < hangsUnder) return Completer<Uint8List?>().future;
    final size = bytesPerFrame;
    return size == null
        ? Uint8List.fromList([9, 9, 9])
        : Uint8List(size * frames.length);
  }
}
