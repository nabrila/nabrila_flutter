import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/native_api.g.dart';

BasicMessageChannel<Object?> _channel(String method) =>
    BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.nabrila.NabrilaNativeApi.$method',
      NabrilaNativeApi.pigeonChannelCodec,
    );

/// The start of a JPEG and [length] bytes in all: nothing in Dart opens it.
Uint8List fakeJpeg(int length) =>
    Uint8List(length)..setAll(0, [0xFF, 0xD8, 0xFF, 0xE0]);

/// A phone that says when a screenshot goes as a JPEG. [answer] gets the
/// pixels, the size and what the PNG weighs. The pictures asked for are in the
/// list that comes back.
List<({Uint8List rgba, int width, int height, int png})> fakeScreenshotJpeg(
  TestDefaultBinaryMessenger messenger,
  Future<Object?> Function(int pngBytes) answer, {
  bool mayPay = true,
}) {
  final asked = <({Uint8List rgba, int width, int height, int png})>[];
  final first = _channel('screenshotJpegMayPay');
  final second = _channel('screenshotJpeg');
  messenger
    ..setMockDecodedMessageHandler<Object?>(first, (_) async => [mayPay])
    ..setMockDecodedMessageHandler<Object?>(second, (message) async {
      final [rgba, width, height, png] = message! as List;
      asked.add((
        rgba: rgba as Uint8List,
        width: width as int,
        height: height as int,
        png: png as int,
      ));
      return await answer(png);
    });
  addTearDown(() {
    messenger
      ..setMockDecodedMessageHandler<Object?>(first, null)
      ..setMockDecodedMessageHandler<Object?>(second, null);
  });
  return asked;
}
