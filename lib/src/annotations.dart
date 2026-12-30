import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'flow_tokens.g.dart';
import 'screenshot_jpeg.dart';

/// Something the tester drew. Coordinates are normalized to `0..1` so the same
/// drawing works on the on-screen canvas and on the exported PNG.
sealed class Annotation {
  const Annotation();
}

/// Free-hand red stroke.
class Stroke extends Annotation {
  const Stroke(this.points);

  final List<Offset> points;
}

/// Opaque black rectangle that hides what is under it.
class Block extends Annotation {
  const Block(this.rect);

  final Rect rect;
}

const Color _strokeColor = FlowTokens.annotationStroke;
const Color _haloColor = FlowTokens.annotationHalo;
const Color _blockColor = FlowTokens.annotationBlock;

/// Stroke width as a fraction of the image width.
const double _strokeWidthFraction = 0.011;

/// The white edge around a stroke, as a fraction of its width on each side:
/// red alone gets lost on a red or dark screen.
const double _haloFraction = 0.35;

/// A smooth line through [points] on a canvas of [size]: each corner of the
/// finger's path becomes a curve through the middle of its two segments.
Path strokePath(List<Offset> points, Size size) {
  Offset at(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
  final path = Path();
  final first = at(points.first);
  path.moveTo(first.dx, first.dy);
  if (points.length == 2) {
    final end = at(points[1]);
    return path..lineTo(end.dx, end.dy);
  }
  for (var i = 1; i < points.length - 1; i++) {
    final corner = at(points[i]);
    final mid = Offset.lerp(corner, at(points[i + 1]), 0.5)!;
    path.quadraticBezierTo(corner.dx, corner.dy, mid.dx, mid.dy);
  }
  final last = at(points.last);
  return path..lineTo(last.dx, last.dy);
}

/// Paints [annotations] over a canvas of [size].
void paintAnnotations(Canvas canvas, Size size, List<Annotation> annotations) {
  final width = size.width * _strokeWidthFraction;
  final halo = width * (1 + 2 * _haloFraction);
  Paint line(Color color, double w) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = w;
  final fill = Paint()..color = _blockColor;
  for (final note in annotations) {
    switch (note) {
      case Stroke(:final points) when points.isEmpty:
        continue;
      case Stroke(:final points) when points.length == 1:
        final center = Offset(
          points.first.dx * size.width,
          points.first.dy * size.height,
        );
        canvas
          ..drawCircle(center, halo / 2, Paint()..color = _haloColor)
          ..drawCircle(center, width / 2, Paint()..color = _strokeColor);
      case Stroke(:final points):
        final path = strokePath(points, size);
        canvas
          ..drawPath(path, line(_haloColor, halo))
          ..drawPath(path, line(_strokeColor, width));
      case Block(:final rect):
        canvas.drawRect(
          Rect.fromLTRB(
            rect.left * size.width,
            rect.top * size.height,
            rect.right * size.width,
            rect.bottom * size.height,
          ),
          fill,
        );
    }
  }
}

/// Painter for the on-screen canvas.
class AnnotationPainter extends CustomPainter {
  AnnotationPainter(this.annotations);

  final List<Annotation> annotations;

  @override
  void paint(Canvas canvas, Size size) =>
      paintAnnotations(canvas, size, annotations);

  @override
  bool shouldRepaint(AnnotationPainter oldDelegate) => true;
}

/// Largest screenshot the SDK sends (architecture.md, section 3.4).
const int maxPngBytes = 1500000;

/// A PNG of [image], always sRGB at 8 bits per channel.
///
/// On a screen with wide color (most iPhones, Apple silicon Macs) the engine
/// keeps its pictures at more bits, and its PNG of one has 16 per channel:
/// larger, slower to make, and refused by the viewer.
Future<Uint8List?> encodePng(ui.Image image) async {
  final narrow = await _to8Bits(image);
  try {
    final data = await (narrow ?? image).toByteData(
      format: ui.ImageByteFormat.png,
    );
    return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    narrow?.dispose();
  }
}

/// A copy of [image] at 8 bits per channel, or null when it already is. The
/// engine clips to sRGB what only a wide screen can show. The size of a pixel
/// tells them apart: `Image.colorSpace` says sRGB for the wide ones too.
Future<ui.Image?> _to8Bits(ui.Image image) async {
  final own = await image.toByteData(format: ui.ImageByteFormat.rawUnmodified);
  if (own == null || own.lengthInBytes <= image.width * image.height * 4) {
    return null;
  }
  final rgba = await image.toByteData();
  if (rgba == null) return null;
  final buffer = await ui.ImmutableBuffer.fromUint8List(
    rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
  );
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: image.width,
    height: image.height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  try {
    final codec = await descriptor.instantiateCodec();
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  } finally {
    descriptor.dispose();
    buffer.dispose();
  }
}

/// A PNG, or the JPEG that goes instead of it, and how much smaller than the
/// picture it was made from it is (1: same size).
typedef FittedPng = ({Uint8List bytes, double scale});

/// Draws [annotations] over [base] and encodes a PNG, or a JPEG of the same
/// pixels when it is clearly lighter (see [jpegInsteadOf]; never without
/// [mayBeJpeg]). If what goes is over [maxPngBytes] it shrinks the picture by a
/// quarter and tries again, starting at the scale [from]: a JPEG that fits
/// keeps the size its PNG would lose. With nothing to draw, the first one is
/// of [base] as it is.
///
/// It answers null when no size could be encoded, or when [stop], asked before
/// each try, says that nobody needs the PNG any more.
Future<FittedPng?> composeAnnotated(
  ui.Image base,
  List<Annotation> annotations, {
  double from = 1,
  bool mayBeJpeg = true,
  bool Function()? stop,
}) async {
  for (var scale = from; scale >= 0.3; scale *= 0.75) {
    if (stop?.call() ?? false) return null;
    final bytes = scale == 1 && annotations.isEmpty
        ? await _encode(base, mayBeJpeg)
        : await _encodeDrawn(base, annotations, scale, mayBeJpeg);
    if (bytes != null && bytes.length <= maxPngBytes) {
      return (bytes: bytes, scale: scale);
    }
  }
  return null;
}

Future<Uint8List?> _encode(ui.Image image, bool mayBeJpeg) async {
  final png = await encodePng(image);
  if (png == null || !mayBeJpeg) return png;
  return await jpegInsteadOf(image, png.length) ?? png;
}

Future<Uint8List?> _encodeDrawn(
  ui.Image base,
  List<Annotation> annotations,
  double scale,
  bool mayBeJpeg,
) async {
  final width = (base.width * scale).round().clamp(1, base.width);
  final height = (base.height * scale).round().clamp(1, base.height);
  final size = Size(width.toDouble(), height.toDouble());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawImageRect(
    base,
    Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );
  paintAnnotations(canvas, size, annotations);
  final picture = recorder.endRecording();
  final ui.Image image;
  try {
    image = await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
  try {
    return await _encode(image, mayBeJpeg);
  } finally {
    image.dispose();
  }
}

/// The drawings could not be put on the screenshot. The report is not sent:
/// without them the boxes that hide what the tester chose to hide would be
/// missing too.
class AnnotationsLostException implements Exception {
  @override
  String toString() => 'AnnotationsLostException';
}
