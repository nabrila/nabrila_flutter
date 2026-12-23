import 'dart:math' as math;
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/rendering.dart';

import 'mask_shape.dart';
import 'surface.dart';

/// Width of the dots that stand for a hidden password, whatever its length.
const double obscuredBarWidth = 72;

/// [local] (in [box]'s own pixels) in the boundary's pixels, or null when
/// the box cannot be placed.
Rect? placeIn(RenderBox box, RenderBox boundary, [Rect? local]) {
  if (!box.attached || !box.hasSize) return null;
  try {
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(boundary),
      local ?? Offset.zero & box.size,
    );
    return rect.isFinite ? rect : null;
  } on Object {
    return null;
  }
}

/// Where [box] paints: its own box, and text that is let out of it
/// ([TextOverflow.visible]) as far as it goes.
Rect paintedBy(RenderBox box) {
  final own = Offset.zero & box.size;
  if (box is! RenderParagraph || box.overflow != TextOverflow.visible) {
    return own;
  }
  return own.expandToInclude(Offset.zero & box.textSize);
}

Color? _colorOf(InlineSpan? span) {
  if (span == null) return null;
  final own = span.style?.color;
  if (own != null) return own;
  Color? found;
  span.visitChildren((child) {
    found = _colorOf(child);
    return found == null;
  });
  return found;
}

/// Lines of dots (bars when the surface is unknown) that replace the text of
/// a [RenderParagraph], one per line, or null when it cannot be measured (then the caller covers the whole box).
List<MaskShape>? paragraphShapes(
  RenderParagraph paragraph,
  RenderBox boundary,
  Color? surface,
) {
  if (!paragraph.attached || !paragraph.hasSize) return null;
  final plain = paragraph.text.toPlainText(includeSemanticsLabels: false);
  if (plain.trim().isEmpty) return const [];
  try {
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: plain.length),
      boxHeightStyle: BoxHeightStyle.max,
    );
    return _bars(
      paragraph,
      boundary,
      boxes,
      barColor(_colorOf(paragraph.text), surface),
      surface,
      paragraph.textDirection,
    );
  } on Object {
    return null;
  }
}

/// Lines of dots that replace the value of a text field, one per line. Empty
/// field: none. Obscured field: one line of fixed width, so the length never
/// shows.
/// Null when it cannot be measured.
List<MaskShape>? editableShapes(
  RenderEditable editable,
  RenderBox boundary,
  Color? surface,
) {
  if (!editable.attached || !editable.hasSize) return null;
  final plain = editable.text?.toPlainText(includeSemanticsLabels: false) ?? '';
  if (plain.isEmpty) return const [];
  try {
    final boxes = editable.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: plain.length),
    );
    return _bars(
      editable,
      boundary,
      boxes,
      barColor(_colorOf(editable.text), surface),
      surface,
      editable.textDirection,
      fixedWidth: editable.obscureText ? obscuredBarWidth : null,
    );
  } on Object {
    return null;
  }
}

List<MaskShape>? _bars(
  RenderBox box,
  RenderBox boundary,
  List<TextBox> boxes,
  Color color,
  Color? surface,
  TextDirection direction, {
  double? fixedWidth,
}) {
  if (boxes.isEmpty) return null;
  final lines = <Rect>[];
  if (boxes.length == 1) {
    final r = boxes[0].toRect();
    if (!r.isFinite) return null;
    lines.add(r);
  } else {
    final sorted = [...boxes]..sort((a, b) => a.bottom.compareTo(b.bottom));
    for (final b in sorted) {
      final r = b.toRect();
      if (!r.isFinite) return null;
      // Same line when it is within half a pixel or its middle falls inside.
      if (lines.isNotEmpty &&
          ((lines.last.bottom - r.bottom).abs() <= 0.5 ||
              (r.center.dy > lines.last.top &&
                  r.center.dy < lines.last.bottom))) {
        lines.last = lines.last.expandToInclude(r);
      } else {
        lines.add(r);
      }
    }
  }
  if (fixedWidth != null) {
    final all = lines.reduce((a, b) => a.expandToInclude(b));
    lines
      ..clear()
      ..add(all);
  }
  if (!box.attached || !box.hasSize) return null;
  final Matrix4 transform;
  try {
    transform = box.getTransformTo(boundary);
  } on Object {
    return null;
  }
  final view = paintedBy(box);
  final bounds = Offset.zero & boundary.size;
  final shapes = <MaskShape>[];
  for (final line in lines) {
    var clipped = line.intersect(view);
    if (clipped.width < 0 || clipped.height < 0) continue;
    // Text wider than the bar over a surface that cannot be read stays under
    // an opaque bar that covers it all: nothing else can hide its dots.
    final unreadable = surface == null;
    if (fixedWidth != null) {
      final want = math.min(fixedWidth, view.width);
      if (clipped.width > want && !unreadable) {
        // The dots of the part the bar does not reach must go too, but not
        // under a bigger bar that would show how long the password is: the
        // whole line is wiped with its surface (an invisible shape) and the
        // fixed bar is drawn on top.
        final wiped = placeIn(box, boundary, clipped);
        if (wiped == null) return null;
        final wide = Rect.fromLTRB(
          wiped.left - line.height * 0.12,
          wiped.top - 1,
          wiped.right + line.height * 0.12,
          wiped.bottom + 1,
        );
        if (wide.overlaps(bounds)) {
          shapes.add(MaskShape.text(wide, surface, surface));
        }
      }
      if (clipped.width <= want || !unreadable) {
        // Exactly [want], so the bar never follows the text.
        clipped = direction == TextDirection.rtl
            ? Rect.fromLTRB(
                math.max(0, clipped.right - want),
                clipped.top,
                clipped.right,
                clipped.bottom,
              )
            : Rect.fromLTRB(
                clipped.left,
                clipped.top,
                math.min(view.width, clipped.left + want),
                clipped.bottom,
              );
      }
    }
    final placed = MatrixUtils.transformRect(transform, clipped);
    if (!placed.isFinite) return null;
    final grown = Rect.fromLTRB(
      placed.left - line.height * 0.12,
      placed.top - 1,
      placed.right + line.height * 0.12,
      placed.bottom + 1,
    );
    // Not cut at the edge of the screen: the rounded corners would cut the
    // text that is still in view.
    if (!grown.overlaps(bounds)) continue;
    // Over a surface it knows, the line becomes dots on that surface; over
    // one it cannot read (an image, a gradient), it stays an opaque bar.
    shapes.add(
      surface == null
          ? MaskShape(grown, color, math.min(4, grown.height * 0.3))
          : MaskShape.text(grown, color, surface),
    );
  }
  return shapes;
}
