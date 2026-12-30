import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/annotations.dart';
import 'package:nabrila/src/capture.dart';
import 'package:nabrila/src/capture_overlay.dart';
import 'package:nabrila/src/flow_tokens.g.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/l10n.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/delete_dir.dart';
import 'support/open_envelope.dart';
import 'support/pump_until.dart';
import 'support/shot.dart';

// The report opens with the frozen picture and its PNG is made meanwhile:
// what may enter that PNG, how many are made, and what a send does while it
// is not ready or cannot be made.

const _secret = Color(0xFF00FF00);
const _later = Color(0xFFFF0000);
final _bug = find.byIcon(Icons.bug_report_outlined);
final _block = Block(const Rect.fromLTRB(0, 0, 0.5, 0.5));

/// A picture no PNG can make small: one byte in, one byte out.
Future<ui.Image> _noise(int width, int height) {
  final random = Random(7);
  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i] = random.nextInt(256);
    // Never the green of the secret nor the red of what comes later.
    pixels[i + 1] = 60 + random.nextInt(120);
    pixels[i + 2] = 60 + random.nextInt(196);
    pixels[i + 3] = 255;
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}

Future<ui.Image> _white(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawPaint(Paint()..color = const Color(0xFFFFFFFF));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

Future<ui.Image> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  return image;
}

/// A maker of PNGs that waits for the test, and what it was asked.
class _Maker {
  final List<({List<Annotation> drawn, double from})> asked = [];
  final List<Completer<FittedPng?>> _open = [];
  bool Function()? stop;
  int running = 0;
  int most = 0;

  Future<FittedPng?> call(
    ui.Image base,
    List<Annotation> annotations, {
    double from = 1,
    bool mayBeJpeg = true,
    bool Function()? stop,
  }) async {
    asked.add((drawn: annotations, from: from));
    this.stop = stop;
    most = max(most, ++running);
    final done = Completer<FittedPng?>();
    _open.add(done);
    try {
      return await done.future;
    } finally {
      running--;
    }
  }

  void finish(List<int>? bytes, {double scale = 1}) => _open
      .removeAt(0)
      .complete(
        bytes == null ? null : (bytes: Uint8List.fromList(bytes), scale: scale),
      );

  void fail() => _open.removeAt(0).completeError(StateError('gpu'));
}

class _NativeView extends PlatformViewController {
  _NativeView(this.viewId);

  @override
  final int viewId;

  @override
  Future<void> create({Size? size, Offset? position}) async {}
  @override
  Future<void> clearFocus() async {}
  @override
  Future<void> dispatchPointerEvent(PointerEvent event) async {}
  @override
  Future<void> dispose() async {}
}

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  setUp(SdkGuard.restart);
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    SdkGuard.restart();
  });

  group('the picture', () {
    /// Captures a screen of noise with a masked secret, which turns red right
    /// after it was photographed.
    Future<ScreenCapture> capture(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(700, 1440)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final noise = (await tester.runAsync(() => _noise(700, 1440)))!;
      addTearDown(noise.dispose);
      final key = GlobalKey();
      Widget page({required bool later}) => Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: later
              ? const ColoredBox(color: _later)
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    RawImage(image: noise, fit: BoxFit.fill),
                    const Center(
                      child: NabrilaMask.solid(
                        child: SizedBox(
                          width: 200,
                          height: 200,
                          child: ColoredBox(color: _secret),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      );
      await tester.pumpWidget(page(later: false));
      final capturing = captureBoundary(
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary,
        1,
        root: key.currentContext! as Element,
      );
      await tester.pump(); // The frame it photographs.
      await tester.pumpWidget(page(later: true));
      return (await tester.runAsync(() async {
        var done = false;
        unawaited(capturing.whenComplete(() => done = true));
        while (!done) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return capturing;
      }))!;
    }

    testWidgets('is taken once, whatever its PNG weighs', (tester) async {
      final shot = await capture(tester);
      expect(
        (shot.image.width, shot.image.height),
        (700, 1440),
        reason: 'the first photo, not a smaller one taken later',
      );
      final pixels = (await tester.runAsync(() => decodeShot(shot.image)))!;
      expect(pixels.find(_later).count, 0);
      expect(pixels.find(_secret).count, 0);
      shot.dispose();
    });

    testWidgets('makes a PNG under 1.5 MB with nothing of a mask nor of what '
        'came after', (tester) async {
      final shot = await capture(tester);
      await tester.runAsync(() async {
        expect(
          (await encodePng(shot.image))!.length,
          greaterThan(maxPngBytes),
          reason: 'or this proves nothing',
        );
        unawaited(shot.prepare());
        final sizes = <(int, int)>{};
        for (final drawn in [
          const <Annotation>[],
          [_block],
        ]) {
          final png = (await shot.toSend(drawn))!;
          expect(png.length, lessThanOrEqualTo(maxPngBytes));
          final image = await _decode(png);
          sizes.add((image.width, image.height));
          final pixels = await decodeShot(image);
          expect(pixels.find(_later).count, 0);
          expect(pixels.find(_secret).count, 0);
          image.dispose();
        }
        expect(sizes, {(394, 810)}, reason: 'three quarters, twice');
        shot.dispose();
      });
    });

    /// The PNG a report sends of [child], whose secret is in the middle.
    Future<Shot> sent(
      WidgetTester tester,
      Widget child, {
      int frames = 5,
    }) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: key,
            child: ColoredBox(
              color: const Color(0xFFFFFFFF),
              child: Center(
                child: SizedBox(width: 200, height: 200, child: child),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return (await tester.runAsync(() async {
        final capturing = captureBoundary(
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary,
          1,
          root: key.currentContext! as Element,
        );
        for (var i = 0; i < frames; i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final shot = (await capturing)!;
        final image = await _decode((await shot.toSend(const []))!);
        final pixels = await decodeShot(image);
        image.dispose();
        shot.dispose();
        return pixels;
      }))!;
    }

    testWidgets('has the mark of a native view, also in its PNG', (
      tester,
    ) async {
      final pixels = await sent(
        tester,
        PlatformViewLink(
          viewType: 'map',
          onCreatePlatformView: (params) =>
              _NativeView(params.id)
                ..create().then((_) => params.onPlatformViewCreated(params.id)),
          surfaceFactory: (_, _) => const ColoredBox(color: _secret),
        ),
      );
      // The view is on the picture, and the veil over the whole of it.
      expect(pixels.find(_secret, tol: 2).count, 0);
      final veiled = Color.alphaBlend(FlowTokens.nativeViewVeil, _secret);
      expect(pixels.find(veiled, tol: 2).count, greaterThan(190 * 190));
    });

    testWidgets('that has to be hidden is hidden in its PNG too', (
      tester,
    ) async {
      final page = SnapshotController(allowSnapshotting: true);
      addTearDown(page.dispose);
      final pixels = await sent(
        tester,
        frames: 40,
        SnapshotWidget(
          controller: page,
          child: const NabrilaMask(child: ColoredBox(color: _secret)),
        ),
      );
      final size = pixels.width * pixels.height;
      expect(pixels.find(const Color(0xFFE5E7EB), tol: 0).count, size);
    });

    testWidgets('that fits is sent pixel by pixel, as the engine encodes it', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final shot = ScreenCapture(
          image: await _noise(200, 300),
          logicalSize: const Size(200, 300),
        );
        expect(await shot.toSend(const []), await encodePng(shot.image));
        shot.dispose();
      });
    });
  });

  group('the PNG', () {
    late _Maker maker;
    late ui.Image image;
    setUp(() async {
      maker = _Maker();
      image = await _white(10, 10);
    });
    ScreenCapture shot([ui.Image? of]) => ScreenCapture(
      image: of ?? image,
      logicalSize: const Size(10, 10),
      compose: maker.call,
    );
    int handles() => image.debugGetOpenHandleStackTraces()!.length;

    test('is made once, and a send waits for it', () async {
      final capture = shot();
      unawaited(capture.prepare());
      unawaited(capture.prepare());
      Uint8List? sent;
      final sending = capture.toSend(const []).then((png) => sent = png);
      await _turn();
      expect(maker.asked, hasLength(1));
      expect(sent, isNull);
      maker.finish([1, 2]);
      await sending;
      expect(sent, [1, 2]);
      expect(maker.asked, hasLength(1));
      capture.dispose();
      expect(handles(), 0);
    });

    test('with drawings starts at the size the bare one ended at', () async {
      final capture = shot();
      unawaited(capture.prepare());
      final sending = capture.toSend([_block]);
      await _turn();
      expect(maker.asked, hasLength(1), reason: 'one at a time');
      maker.finish([1], scale: 0.5625);
      await _turn();
      expect(maker.asked.last.drawn, [_block]);
      expect(maker.asked.last.from, 0.5625);
      maker.finish([2], scale: 0.5625);
      expect(await sending, [2]);
      expect(maker.most, 1);
      capture.dispose();
    });

    test('of the next report waits for the one still being made', () async {
      final first = shot();
      final running = first.prepare();
      first.dispose();
      final second = shot(await _white(10, 10));
      final next = second.prepare(after: running);
      await _turn();
      expect(maker.asked, hasLength(1));
      maker.finish(null);
      await _turn();
      expect(maker.asked, hasLength(2));
      maker.finish([1]);
      await next;
      expect(maker.most, 1);
      second.dispose();
    });

    test('is not started once the flow is closed', () async {
      final capture = shot()..dispose();
      await capture.prepare();
      expect(maker.asked, isEmpty);
      expect(handles(), 0);
    });

    test('keeps the picture until it ends when the flow closes, and goes no '
        'further', () async {
      final capture = shot();
      final running = capture.prepare();
      await _turn();
      expect(maker.stop!(), isFalse);
      capture
        ..dispose()
        ..dispose();
      expect(maker.stop!(), isTrue);
      expect(handles(), 1, reason: 'the engine still reads it');
      maker.finish(null);
      await running;
      expect(handles(), 0);
    });

    test('stops between two sizes', () async {
      final big = await _noise(700, 1440);
      var looks = 0;
      final png = await composeAnnotated(
        big,
        const [],
        stop: () => ++looks > 1,
      );
      expect(png, isNull);
      expect(looks, 2, reason: 'one size was made, and no other');
      big.dispose();
    });

    test('of a report being sent is finished though the app went', () async {
      final capture = shot();
      unawaited(capture.prepare());
      final sending = capture.toSend([_block]);
      await _turn();
      capture.dispose();
      expect(maker.stop!(), isFalse);
      maker.finish([1]);
      await _turn();
      maker.finish([2]);
      expect(await sending, [2]);
      expect(handles(), 0);
    });

    test('that failed is tried once more by the send', () async {
      final capture = shot();
      final running = capture.prepare();
      await _turn();
      maker.fail();
      await running;
      expect(SdkGuard.errors, 1);
      final sending = capture.toSend(const []);
      await _turn();
      maker.finish([3]);
      expect(await sending, [3]);
      capture.dispose();
      expect(handles(), 0);
    });

    test('that cannot be made leaves the report without a picture, never '
        'without its drawings', () async {
      final capture = shot();
      unawaited(capture.prepare());
      await _turn();
      maker.fail();
      final bare = capture.toSend(const []);
      await _turn();
      maker.fail();
      expect(await bare, isNull);
      expect(SdkGuard.errors, 1, reason: 'one capture, one error');

      final drawn = expectLater(
        capture.toSend([_block]),
        throwsA(isA<AnnotationsLostException>()),
      );
      await _turn();
      maker.fail();
      await drawn;
      capture.dispose();
      expect(handles(), 0);
    });
  });

  group('the flow', () {
    late _Maker maker;
    final posts = <Uint8List>[];
    String? link;

    /// Opens the flow over a capture whose PNG waits, and presses Send.
    Future<void> send(WidgetTester tester) async {
      posts.clear();
      maker = _Maker();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          link = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final dir = Directory.systemTemp.createTempSync('nabrila-encoding-test');
      addTearDown(() => deleteDir(dir));
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((request) async {
          if (request.method == 'POST') posts.add(request.bodyBytes);
          return http.Response('{"id":"rep1","keyCustody":"none"}', 201);
        }),
      );
      addTearDown(runtime.delivery.dispose);
      final capture = ScreenCapture(
        image: (await tester.runAsync(() => _white(100, 200)))!,
        logicalSize: const Size(100, 200),
        compose: maker.call,
      );
      addTearDown(capture.dispose);
      unawaited(capture.prepare());
      await tester.pumpWidget(
        NabrilaCaptureOverlay(
          capture: capture,
          runtime: runtime,
          strings: NabrilaStrings.forLocale(const Locale('en')),
          buildManifest: (input) => {'schemaVersion': 1, 'note': input.note},
          onClose: () {},
          locate: (_) => throw StateError('no point'),
        ),
      );
      await tester.tap(find.text('Next'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'It broke');
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pump();
    }

    Future<OpenedReport> received(WidgetTester tester) async {
      await pumpUntil(tester, () => link != null);
      expect(find.text('Report ready'), findsOneWidget);
      final key = base64Url.decode(
        base64Url.normalize(link!.split('#k=').last),
      );
      return (await tester.runAsync(() => openEnvelope(posts.single, key)))!;
    }

    setUp(() => link = null);

    testWidgets('a send before the PNG is ready says so and waits', (
      tester,
    ) async {
      await send(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(find.text('Sending…'), findsOneWidget);
      expect(posts, isEmpty);

      maker.finish([9, 8, 7]);
      final report = await received(tester);
      expect(report.png, [9, 8, 7]);
      expect(report.manifest['note'], 'It broke');
      expect(maker.asked, hasLength(1));
    });

    testWidgets('a PNG that cannot be made does not lose the report', (
      tester,
    ) async {
      await send(tester);
      maker.fail();
      await tester.pump();
      maker.fail();
      final report = await received(tester);
      expect(report.png, isNull);
      expect(report.manifest['note'], 'It broke');
    });
  });

  group('the scope', () {
    /// Every handle to a picture made since the flow was opened.
    final open = <ui.Image>{};

    Future<void> openFlow(WidgetTester tester) async {
      final noise = (await tester.runAsync(() => _noise(400, 1200)))!;
      addTearDown(noise.dispose);
      final dir = Directory.systemTemp.createTempSync('nabrila-encoding-test');
      addTearDown(() => deleteDir(dir));
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
      );
      addTearDown(runtime.delivery.dispose);
      Nabrila.debugSetRuntime(runtime);
      await tester.pumpWidget(
        NabrilaScope(
          child: MaterialApp(
            home: RawImage(image: noise, fit: BoxFit.fill),
          ),
        ),
      );
      open.clear();
      ui.Image.onCreate = open.add;
      ui.Image.onDispose = open.remove;
      addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
      await tester.runAsync(() async => tester.tap(_bug));
      await pumpUntil(tester, () => find.text('Next').evaluate().isNotEmpty);
      expect(open, isNotEmpty);
    }

    for (final (how, leave) in <(String, Future<void> Function(WidgetTester))>[
      ('closing it', (tester) => tester.tap(find.byTooltip('Cancel'))),
      ('the SDK turning off', (_) async => SdkGuard.disable('test')),
      ('the app going', (tester) => tester.pumpWidget(const SizedBox())),
    ]) {
      testWidgets('lets go of the picture after $how', (tester) async {
        await openFlow(tester);
        await leave(tester);
        await pumpUntil(tester, () => open.isEmpty);
        expect(open, isEmpty);
        expect(SdkGuard.errors, 0);
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });
}
