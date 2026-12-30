import 'dart:typed_data';
import 'dart:ui' as ui;

import 'native_channel.dart';

/// How long the phone has to make the JPEG of a screenshot. It takes a few
/// milliseconds; past this the PNG, which is already made, goes.
const Duration _patience = Duration(seconds: 2);

/// The JPEG to send of [image] instead of its PNG of [pngBytes], or null when
/// the PNG goes. The phone says which one, with the rule both SDKs share
/// (`ScreenshotJpeg` in the native core): only a JPEG that is clearly lighter,
/// as on a screen full of photos.
///
/// It never fails: without a native side (tests, desktop), when it breaks or
/// takes too long, the PNG goes.
Future<Uint8List?> jpegInsteadOf(ui.Image image, int pngBytes) async {
  // Held to the end: past [_patience] nobody else holds it.
  final own = image.clone();
  final making = _make(own, pngBytes).whenComplete(own.dispose);
  try {
    return await making.timeout(_patience);
  } on Object {
    return null;
  }
}

Future<Uint8List?> _make(ui.Image image, int pngBytes) async {
  if (!await nativeApi.screenshotJpegMayPay(pngBytes)) return null;
  // sRGB at 8 bits per channel, on wide-color screens too: what the PNG has.
  final rgba = await image.toByteData();
  if (rgba == null) return null;
  final jpeg = await nativeApi.screenshotJpeg(
    rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
    image.width,
    image.height,
    pngBytes,
  );
  return jpeg != null && isJpeg(jpeg) && jpeg.length < pngBytes ? jpeg : null;
}

/// Whether [picture], one of the two kinds a report sends, is the JPEG.
bool isJpeg(Uint8List picture) =>
    picture.length > 2 && picture[0] == 0xFF && picture[1] == 0xD8;
