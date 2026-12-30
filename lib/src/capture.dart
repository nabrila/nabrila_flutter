import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'annotations.dart';
import 'guard.dart';
import 'masking/mask_shape.dart';
import 'masking/mask_touches.dart';
import 'native_views.dart';
import 'replay/replay_masks.dart';
import 'screenshot_jpeg.dart';

/// Longest side of the exported picture, in pixels.
const int maxImageSide = 1440;

/// A frozen frame of the app, already masked, and the PNG a report sends of
/// it, or the JPEG that goes instead (see [composeAnnotated]). The flow only
/// needs the picture, so it opens right away and the rest is made meanwhile
/// (see [prepare]).
class ScreenCapture {
  ScreenCapture({
    required this.image,
    required this.logicalSize,
    this._compose = composeAnnotated,
  });

  final ui.Image image;
  final Size logicalSize;
  final Future<FittedPng?> Function(
    ui.Image base,
    List<Annotation> annotations, {
    double from,
    bool mayBeJpeg,
    bool Function()? stop,
  })
  _compose;

  Future<FittedPng?>? _bare;
  bool _failed = false;
  bool _sending = false;
  bool _disposed = false;

  /// Starts on the PNG while the person marks the picture, once [after] (the
  /// PNG of an earlier capture) is over: only one is made at a time. The
  /// answer ends with the work and never fails.
  Future<void> prepare({Future<void>? after}) async {
    if (!_disposed) await (_bare ??= _encode(image, after: after));
  }

  /// What the picture to send weighs with nothing drawn on it, PNG or JPEG,
  /// once [prepare] made it; null when it could not.
  Future<int?> get bareBytes async => (await _bare)?.bytes.length;

  /// The picture to send, with [annotations] on it, waiting for the one being
  /// made. Null when the phone cannot make it, not even on a second try: the
  /// report goes without a picture. It never leaves out the [annotations]; it
  /// throws [AnnotationsLostException].
  Future<Uint8List?> toSend(List<Annotation> annotations) async {
    // Held to the end: a flow that closes meanwhile does not stop the report.
    final held = image.clone();
    _sending = true;
    try {
      final bare = await _bare;
      if (annotations.isEmpty) {
        return (bare ?? await (_bare = _encode(held)))?.bytes;
      }
      final FittedPng? drawn;
      try {
        // At the size the bare one was sent at: going down to it again from
        // the full picture would encode a big photo screen several times.
        // One that went as a PNG with nothing on it is of text or flat colors:
        // whoever pressed send does not wait for a JPEG that would lose again.
        drawn = await _compose(
          held,
          annotations,
          from: bare?.scale ?? 1,
          mayBeJpeg: bare == null || isJpeg(bare.bytes),
        );
      } on Object {
        throw AnnotationsLostException();
      }
      return drawn?.bytes ?? (throw AnnotationsLostException());
    } finally {
      _sending = false;
      held.dispose();
    }
  }

  Future<FittedPng?> _encode(ui.Image picture, {Future<void>? after}) async {
    // A handle of its own: the flow may close, and let go of [image], while
    // the engine reads it.
    final own = picture.clone();
    try {
      await after;
      return await _compose(own, const [], stop: () => _disposed && !_sending);
    } on Object catch (error, stack) {
      // One internal error per capture, however many times it is tried.
      if (!_failed) SdkGuard.record('capture.png', error, stack);
      _failed = true;
      return null;
    } finally {
      own.dispose();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

/// Freezes [boundary] with `RepaintBoundary.toImage`. The text and images
/// of every `NabrilaMask` and the value of every text field under [root] are
/// covered by opaque shapes drawn over the picture, the same ones the replay
/// uses. The picture is at most [maxImageSide] px on its longest side. Native
/// views under [root] are marked with [nativeLabel] (see
/// [paintNativePlaceholders]). While one of the [touches] may have lit
/// something in a mask, every mask is covered whole. Everything is covered
/// before the picture is returned, and the app is never photographed again:
/// a PNG over 1.5 MB is made smaller from this same picture.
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
  final ratio = math.min(
    devicePixelRatio,
    maxImageSide / math.max(logical.width, logical.height),
  );

  SchedulerBinding.instance.scheduleFrame();
  await SchedulerBinding.instance.endOfFrame;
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
  return ScreenCapture(image: image, logicalSize: logical);
}

/// A picture of the size it would have had, with nothing of the app in it.
Future<ScreenCapture> _hidden(Size logical, double ratio, String? label) async {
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
  return ScreenCapture(image: image, logicalSize: logical);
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
