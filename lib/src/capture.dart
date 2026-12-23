import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'annotations.dart';
import 'masking/mask_shape.dart';
import 'masking/mask_touches.dart';
import 'native_views.dart';
import 'replay/replay_masks.dart';

/// Longest side of the exported PNG, in pixels.
const int maxImageSide = 1440;

/// A frozen frame of the app and its PNG encoding.
class ScreenCapture {
  ScreenCapture({
    required this.image,
    required this.png,
    required this.logicalSize,
    required this.pixelRatio,
  });

  final ui.Image image;
  final Uint8List png;
  final Size logicalSize;
  final double pixelRatio;

  void dispose() => image.dispose();
}

/// Freezes [boundary] with `RepaintBoundary.toImage`. The text and images
/// of every `NabrilaMask` and the value of every text field under [root] are
/// covered by opaque shapes drawn over the picture, the same ones the replay
/// uses. The picture is at most [maxImageSide] px on its longest side; if the
/// PNG is over 1.5 MB it is captured again with a lower `pixelRatio`. Native
/// views under [root] are marked with [nativeLabel] (see
/// [paintNativePlaceholders]). While one of the [touches] may have lit
/// something in a mask, every mask is covered whole.
///
/// When something private is still out of its place after about half a second
/// (a page that shows an old picture, a finger that carries it, the menu of a
/// masked control) no shape would cover it: the whole screen goes hidden, with
/// [hiddenLabel] on it. Whoever shook the phone still gets their report.
Future<ScreenCapture?> captureBoundary(
  RenderRepaintBoundary boundary,
  double devicePixelRatio, {
  Element? root,
  String? nativeLabel,
  String? hiddenLabel,
  MaskTouches? touches,
}) async {
  final logical = boundary.size;
  if (logical.isEmpty) return null;
  var ratio = math.min(
    devicePixelRatio,
    maxImageSide / math.max(logical.width, logical.height),
  );

  {
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    while (true) {
      // A page transition can show an old picture of the screen that is not
      // where the masks were measured (CL-04): wait for it to end.
      if (root != null && !await _settled(root, boundary, touches)) {
        return _hidden(logical, ratio, hiddenLabel);
      }
      // Shapes and native view rects are measured together in the same frame
      // as `toImage`, with no `await` between, or they would not match.
      var fields = const <MaskShape>[];
      var native = const <Rect>[];
      try {
        if (root != null) {
          final scan = scanMasks(root, boundary, touches: touches);
          fields = scan.shapes;
          native = scan.native;
        }
      } on Object {
        // A field that cannot be placed would be exported in the clear.
        return _hidden(logical, ratio, hiddenLabel);
      }
      var image = await boundary.toImage(pixelRatio: ratio);
      if (native.isNotEmpty || fields.isNotEmpty) {
        image = await _marked(image, native, ratio, nativeLabel, fields);
      }
      final png = await encodePng(image);
      if (png == null) {
        image.dispose();
        return null;
      }
      if (png.length <= maxPngBytes || ratio <= 0.3) {
        return ScreenCapture(
          image: image,
          png: png,
          logicalSize: logical,
          pixelRatio: ratio,
        );
      }
      image.dispose();
      ratio *= 0.75;
    }
  }
}

/// A picture of the size it would have had, with nothing of the app in it.
Future<ScreenCapture?> _hidden(
  Size logical,
  double ratio,
  String? label,
) async {
  final size = Size(
    (logical.width * ratio).ceilToDouble(),
    (logical.height * ratio).ceilToDouble(),
  );
  final recorder = ui.PictureRecorder();
  paintHidden(Canvas(recorder), size, ratio, label: label);
  final picture = recorder.endRecording();
  final ui.Image image;
  try {
    image = await picture.toImage(size.width.toInt(), size.height.toInt());
  } finally {
    picture.dispose();
  }
  final png = await encodePng(image);
  if (png == null) {
    image.dispose();
    return null;
  }
  return ScreenCapture(
    image: image,
    png: png,
    logicalSize: logical,
    pixelRatio: ratio,
  );
}

/// Frames to wait for a snapshot transition to end (about half a second).
const int _maxSettleFrames = 30;

/// Whether everything private under [root] is where its box says, waiting up
/// to [_maxSettleFrames] frames for it (see [MaskScan.frozen]).
Future<bool> _settled(
  Element root,
  RenderBox boundary,
  MaskTouches? touches,
) async {
  for (var frame = 0; ; frame++) {
    bool frozen;
    try {
      frozen =
          (touches?.carries ?? false) ||
          scanMasks(root, boundary, touches: touches).frozen;
    } on Object {
      frozen = true;
    }
    if (!frozen) return true;
    if (frame >= _maxSettleFrames) return false;
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
  }
}

Future<ui.Image> _marked(
  ui.Image raw,
  List<Rect> native,
  double ratio,
  String? label,
  List<MaskShape> fields,
) => paintOver(
  raw,
  fields,
  ratio,
  paintExtra: (canvas) =>
      paintNativePlaceholders(canvas, native, ratio, label: label),
);
