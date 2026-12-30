import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/annotations.dart';

// On a screen with wide color the engine hands over pictures of more than 8
// bits per channel. What a report sends of them is always an 8-bit sRGB PNG:
// the viewer refused the 16-bit ones and the report opened without its
// screenshot.

/// The bit depth a PNG declares (`IHDR`, byte 24).
int _depth(Uint8List png) => png[24];

/// A row of [colors], each red, green and blue in extended sRGB.
Future<ui.Image> _wide(List<List<double>> colors) {
  final pixels = Float32List.fromList([
    for (final color in colors) ...[...color, 1],
  ]);
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels.buffer.asUint8List(),
    colors.length,
    1,
    ui.PixelFormat.rgbaFloat32,
    done.complete,
    targetFormat: ui.TargetPixelFormat.rgbaFloat32,
  );
  return done.future;
}

Future<Uint8List> _enginePng(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();

Future<List<List<int>>> _pixels(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final rgba = (await image.toByteData())!.buffer.asUint8List();
  codec.dispose();
  image.dispose();
  return [
    for (var i = 0; i < rgba.length; i += 4) [...rgba.sublist(i, i + 4)],
  ];
}

void main() {
  test('a wide-color picture is sent at 8 bits, converted to sRGB', () async {
    final image = await _wide([
      // Display P3 red and a softer P3 orange, as the engine keeps them.
      [1.0931, -0.2267, -0.1501],
      [0.8596, 0.3704, 0.1234],
      // Plain sRGB: #3366CC, white and black.
      [0.2, 0.4, 0.8],
      [1, 1, 1],
      [0, 0, 0],
    ]);
    addTearDown(image.dispose);
    expect(
      _depth(await _enginePng(image)),
      16,
      reason: 'or this proves nothing',
    );

    final sent = await composeAnnotated(image, const []);
    expect(sent!.scale, 1);
    expect(_depth(sent.bytes), 8);
    expect(await _pixels(sent.bytes), [
      [255, 0, 0, 255],
      [219, 94, 31, 255],
      [0x33, 0x66, 0xCC, 255],
      [255, 255, 255, 255],
      [0, 0, 0, 255],
    ]);
  });

  test('an 8-bit picture is sent as the engine encodes it', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
      ..drawCircle(
        const ui.Offset(20, 20),
        15,
        ui.Paint()..color = const ui.Color(0xFF3366CC),
      );
    final picture = recorder.endRecording();
    final image = await picture.toImage(40, 40);
    addTearDown(image.dispose);
    picture.dispose();
    final png = (await encodePng(image))!;
    expect(_depth(png), 8);
    expect(png, await _enginePng(image));
  });
}
