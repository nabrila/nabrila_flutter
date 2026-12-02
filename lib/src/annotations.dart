import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'flow_tokens.g.dart';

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

/// Largest PNG the SDK sends (architecture.md, section 3.4).
const int maxPngBytes = 1500000;

Future<Uint8List?> encodePng(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Draws [annotations] over [base] and encodes a PNG. If it is over
/// [maxBytes] it shrinks the picture by a quarter and tries again.
Future<Uint8List?> composeAnnotated(
  ui.Image base,
  List<Annotation> annotations, {
  int maxBytes = maxPngBytes,
}) async {
  var scale = 1.0;
  Uint8List? bytes;
  while (scale >= 0.3) {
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
    final image = await picture.toImage(width, height);
    picture.dispose();
    bytes = await encodePng(image);
    image.dispose();
    if (bytes != null && bytes.length <= maxBytes) return bytes;
    scale *= 0.75;
  }
  return bytes;
}

/// The drawings could not be put on the screenshot. The report is not sent:
/// without them the boxes that hide what the tester chose to hide would be
/// missing too.
class AnnotationsLostException implements Exception {
  @override
  String toString() => 'AnnotationsLostException';
}

/// The PNG to send: [png] as captured when there are no [annotations],
/// otherwise [base] with them drawn on. Never falls back to the bare
/// capture when drawing fails; it throws [AnnotationsLostException].
Future<Uint8List> screenshotToSend(
  ui.Image base,
  Uint8List png,
  List<Annotation> annotations, {
  Future<Uint8List?> Function(ui.Image, List<Annotation>) compose =
      composeAnnotated,
}) async {
  if (annotations.isEmpty) return png;
  final Uint8List? drawn;
  try {
    drawn = await compose(base, annotations);
  } on Object {
    throw AnnotationsLostException();
  }
  if (drawn == null) throw AnnotationsLostException();
  return drawn;
}
