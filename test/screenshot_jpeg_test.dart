import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/annotations.dart';
import 'package:nabrila/src/capture.dart';

import 'support/fake_jpeg.dart';

// A screen full of photos goes as a JPEG when the phone says it is clearly
// lighter than its PNG. Whatever goes wrong with it, the PNG goes.

final _block = Block(const Rect.fromLTRB(0, 0, 0.5, 0.5));

Future<ui.Image> _noise(int width, int height) {
  final random = Random(7);
  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < pixels.length; i++) {
    pixels[i] = i % 4 == 3 ? 255 : random.nextInt(256);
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

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late ui.Image image;
  late Uint8List png;

  setUp(() async {
    image = await _noise(120, 200);
    png = (await encodePng(image))!;
  });
  tearDown(() => image.dispose());

  ScreenCapture shot([ui.Image? of]) => ScreenCapture(
    image: (of ?? image).clone(),
    logicalSize: const Size(120, 200),
  );

  test('the JPEG goes when the phone gives one, made of the same pixels as '
      'the PNG', () async {
    final asked = fakeScreenshotJpeg(messenger, (_) async => [fakeJpeg(900)]);
    final capture = shot();
    expect(await capture.toSend(const []), fakeJpeg(900));
    expect(await capture.bareBytes, 900, reason: 'the video is planned by it');
    final (:rgba, :width, :height, png: weight) = asked.single;
    expect((width, height, weight), (120, 200, png.length));
    expect(rgba, (await image.toByteData())!.buffer.asUint8List());
    capture.dispose();
  });

  test('the PNG goes byte for byte when the phone gives none', () async {
    fakeScreenshotJpeg(messenger, (_) async => [null]);
    final capture = shot();
    expect(await capture.toSend(const []), png);
    expect(await capture.bareBytes, png.length);
    capture.dispose();
  });

  test('the pixels are not even read when it could not save enough', () async {
    final asked = fakeScreenshotJpeg(
      messenger,
      (_) async => [fakeJpeg(9)],
      mayPay: false,
    );
    expect((await composeAnnotated(image, const []))!.bytes, png);
    expect(asked, isEmpty);
  });

  for (final (what, answer) in <(String, Future<Object?> Function(int))>[
    ('fails', (_) async => ['boom', 'no memory', null]),
    ('answers nonsense', (_) async => 'hello'),
    ('gives something else', (_) async => [Uint8List(9)]),
    ('gives a heavier one', (png) async => [fakeJpeg(png)]),
  ]) {
    test('the PNG goes when the phone $what', () async {
      fakeScreenshotJpeg(messenger, answer);
      expect((await composeAnnotated(image, const []))!.bytes, png);
    });
  }

  test('the PNG goes without a native side', () async {
    expect((await composeAnnotated(image, const []))!.bytes, png);
  });

  testWidgets('the PNG goes when the phone never answers', (tester) async {
    final asked = fakeScreenshotJpeg(messenger, (_) => Completer().future);
    FittedPng? sent;
    // Its clock is the test's: the engine works in the real one.
    unawaited(composeAnnotated(image, const []).then((made) => sent = made));
    while (asked.isEmpty) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(sent, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(sent!.bytes, png);
  });

  test('drawings are in the pixels of the JPEG too', () async {
    final asked = fakeScreenshotJpeg(messenger, (_) async => [fakeJpeg(900)]);
    final capture = shot();
    await capture.toSend(const []);
    expect(await capture.toSend([_block]), fakeJpeg(900));
    expect(asked, hasLength(2));
    // The middle of the block: one color, where the noise had none.
    final drawn = asked.last.rgba;
    List<int> at(int x, int y) =>
        drawn.sublist((y * 120 + x) * 4).sublist(0, 3);
    expect({for (var x = 5; x < 50; x++) at(x, 40).join(',')}, hasLength(1));
    capture.dispose();
  });

  test(
    'whoever drew on a screen that goes as a PNG waits for no JPEG',
    () async {
      final asked = fakeScreenshotJpeg(messenger, (_) async => [null]);
      final capture = shot();
      await capture.prepare();
      await capture.toSend([_block]);
      expect(asked, hasLength(1));
      capture.dispose();
    },
  );

  test('a JPEG that fits keeps the size its PNG would lose', () async {
    final big = await _noise(700, 1000);
    expect((await encodePng(big))!.length, greaterThan(maxPngBytes));
    final asked = fakeScreenshotJpeg(
      messenger,
      (_) async => [fakeJpeg(700000)],
    );
    final sent = (await composeAnnotated(big, const []))!;
    expect((sent.scale, sent.bytes.length), (1, 700000));
    expect(asked, hasLength(1));
    big.dispose();
  });

  test('a JPEG over the limit is made smaller too', () async {
    final big = await _noise(700, 1000);
    final asked = fakeScreenshotJpeg(
      messenger,
      (png) async => [fakeJpeg(png > 2000000 ? maxPngBytes + 1 : 900)],
    );
    final sent = (await composeAnnotated(big, const []))!;
    expect((sent.scale, sent.bytes.length), (0.75, 900));
    expect(asked.map((one) => one.width), [700, 525]);
    big.dispose();
  });
}
