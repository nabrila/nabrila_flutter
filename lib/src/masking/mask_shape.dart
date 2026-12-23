import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../flow_tokens.g.dart';

/// Neutral block on light surfaces.
const Color lightPlaceholder = FlowTokens.maskLightPlaceholder;

/// Neutral block on dark surfaces.
const Color darkPlaceholder = FlowTokens.maskDarkPlaceholder;

/// One opaque shape that hides private content, in the boundary's logical
/// pixels. The screenshot and the replay paint the same shapes.
///
/// A block is [rect] filled with [color]. A line of text ([erase] set) is
/// [rect] filled with the surface behind it, so the letters are gone and the
/// design stays, and then a row of dots in [color] where the letters were.
class MaskShape {
  const MaskShape(this.rect, this.color, [this.radius = 0])
    : erase = null,
      window = null;

  /// A line of hidden text over [surface], drawn as dots in [ink].
  const MaskShape.text(this.rect, Color ink, Color surface)
    : color = ink,
      erase = surface,
      radius = 0,
      window = null;

  MaskShape._through(MaskShape shape, this.window)
    : rect = shape.rect,
      color = shape.color,
      radius = shape.radius,
      erase = shape.erase;

  final Rect rect;
  final Color color;

  /// Corner radius in logical pixels.
  final double radius;

  /// Surface that wipes the line before the dots; null for a block.
  final Color? erase;

  /// Where it shows when a list cuts it; null when it is whole.
  final Rect? window;

  /// The part of it that shows through [window], null when nothing does.
  MaskShape? through(Rect? window) {
    if (window == null) return this;
    if (!rect.overlaps(window)) return null;
    return window.expandToInclude(rect) == window
        ? this
        : MaskShape._through(this, window);
  }
}

/// Adds to [out] the part of [shape] that shows through [window], if any.
void addThrough(Rect? window, MaskShape shape, List<MaskShape> out) {
  if (shape.through(window) case final shown?) out.add(shown);
}

/// [r] in the picture's pixels, grown outward to whole ones.
Rect _wholePixels(Rect r, double scale) => Rect.fromLTRB(
  (r.left * scale).floorToDouble(),
  (r.top * scale).floorToDouble(),
  (r.right * scale).ceilToDouble(),
  (r.bottom * scale).ceilToDouble(),
);

/// Neutral color for placeholders over [surface].
Color placeholderOn(Color? surface) =>
    (surface ?? FlowTokens.maskLightSurface).computeLuminance() < 0.4
    ? darkPlaceholder
    : lightPlaceholder;

/// Paints [shapes] on [canvas]. [scale] turns logical pixels into the
/// picture's pixels; every shape grows outward to whole pixels so it never
/// leaves a sliver of what is behind it. Colors are always opaque.
void paintMaskShapes(Canvas canvas, Iterable<MaskShape> shapes, double scale) {
  for (final shape in shapes) {
    final px = _wholePixels(shape.rect, scale);
    if (px.isEmpty) continue;
    final window = shape.window;
    if (window == null) {
      _paintShape(canvas, px, shape, scale);
      continue;
    }
    canvas
      ..save()
      ..clipRect(_wholePixels(window, scale), doAntiAlias: false);
    _paintShape(canvas, px, shape, scale);
    canvas.restore();
  }
}

void _paintShape(Canvas canvas, Rect px, MaskShape shape, double scale) {
  final erase = shape.erase;
  if (erase != null) {
    _paintTextLine(canvas, px, erase, shape.color);
    return;
  }
  final radius = math.min(shape.radius * scale, px.shortestSide / 2);
  final paint = Paint()
    ..isAntiAlias = radius > 0
    ..color = shape.color.withAlpha(0xFF);
  if (radius <= 0) {
    canvas.drawRect(px, paint);
  } else {
    canvas.drawRRect(
      RRect.fromRectAndRadius(px, Radius.circular(radius)),
      paint,
    );
  }
}

/// Wipes [px] with [surface] (square corners: every pixel of the line goes)
/// and draws dots in [ink] across the width the text had, so the line reads
/// as hidden text in the app's own colors. Only the length of the line shows,
/// never its letters or the length of its words.
void _paintTextLine(Canvas canvas, Rect px, Color surface, Color ink) {
  canvas.drawRect(
    px,
    Paint()
      ..isAntiAlias = false
      ..color = surface.withAlpha(0xFF),
  );
  final h = px.height;
  final d = math.max(2.0, h * 0.3);
  final pad = h * 0.12;
  final width = px.width - 2 * pad;
  if (width < d) return;
  final count = math.max(1, ((width - d) / (d * 1.9)).floor() + 1);
  final step = count == 1 ? 0.0 : (width - d) / (count - 1);
  final y = px.top + h * 0.55;
  final dot = Paint()
    ..isAntiAlias = true
    ..color = ink.withAlpha(0xFF);
  for (var i = 0; i < count; i++) {
    canvas.drawCircle(Offset(px.left + pad + d / 2 + i * step, y), d / 2, dot);
  }
}

/// Paints [shapes] over [raw] and returns the new picture; [raw] is
/// disposed. [paintExtra] draws on top (native view marks).
Future<ui.Image> paintOver(
  ui.Image raw,
  List<MaskShape> shapes,
  double scale, {
  void Function(Canvas canvas)? paintExtra,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawImage(raw, Offset.zero, Paint());
  paintMaskShapes(canvas, shapes, scale);
  paintExtra?.call(canvas);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(raw.width, raw.height);
  } finally {
    picture.dispose();
    raw.dispose();
  }
}
