import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'annotations.dart';
import 'masking/mask_shape.dart';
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
/// uses. Null when a page transition under [root] still shows an old picture
/// after about half a second: the masks may not be in it. The picture is
/// at most [maxImageSide] px on its longest side; if the PNG is over 1.5 MB it
/// is captured again with a lower `pixelRatio`. Native views under [root]
/// are marked with [nativeLabel] (see [paintNativePlaceholders]).
Future<ScreenCapture?> captureBoundary(
  RenderRepaintBoundary boundary,
  double devicePixelRatio, {
  Element? root,
  String? nativeLabel,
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
    // A page transition can show an old picture of the screen that is not
    // where the masks were measured: wait for it to end, or give up.
    if (root != null && !await _settled(root, boundary)) return null;
    while (true) {
      var native = const <Rect>[];
      try {
        if (root != null) native = scanNativeViews(root, boundary);
      } on Object {
        native = const [];
      }
      // A transition may have started since the last frame; its old picture
      // would carry no masks (CL-04).
      if (root != null && !await _settled(root, boundary)) return null;
      // The shapes are measured in the same frame as `toImage`, with no
      // `await` between, or they would not match the picture.
      var fields = const <MaskShape>[];
      try {
        if (root != null) fields = scanMasks(root, boundary).shapes;
      } on Object {
        // A field that cannot be placed would be exported in the clear.
        return null;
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

/// Frames to wait for a snapshot transition to end (about half a second).
const int _maxSettleFrames = 30;

/// Whether no `SnapshotWidget` shows an old picture under [root], waiting
/// up to [_maxSettleFrames] frames for it.
Future<bool> _settled(Element root, RenderBox boundary) async {
  for (var frame = 0; ; frame++) {
    bool frozen;
    try {
      frozen = scanMasks(root, boundary).frozen;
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
