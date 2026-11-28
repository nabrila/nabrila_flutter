import 'package:flutter/rendering.dart';

/// Corner radius, in logical pixels, of a clip that wraps [target] or sits
/// right inside it and has about its size; 0 when there is none. A block
/// with that radius never leaves a corner of the content in view, because
/// the clip already cut it.
double clipRadiusOf(RenderBox target) {
  if (!target.hasSize) return 0;
  var up = target.parent;
  for (var depth = 0; up != null && depth < 10; depth++) {
    final radius = _radius(up, target.size);
    if (radius != null) return radius;
    up = up.parent;
  }
  RenderObject? down = target;
  for (var depth = 0; down != null && depth < 10; depth++) {
    final radius = _radius(down, target.size);
    if (radius != null) return radius;
    RenderObject? first;
    down.visitChildren((child) => first ??= child);
    down = first;
  }
  return 0;
}

double? _radius(RenderObject object, Size size) {
  try {
    if (object is! RenderBox || !object.hasSize) return null;
    if ((object.size.width - size.width).abs() > 2 ||
        (object.size.height - size.height).abs() > 2) {
      return null;
    }
    BorderRadius? radius;
    if (object is RenderClipRRect) {
      radius = object.borderRadius.resolve(object.textDirection);
    } else if (object is RenderPhysicalModel) {
      radius = object.borderRadius;
    } else if (object is RenderPhysicalShape) {
      final clipper = object.clipper;
      if (clipper is ShapeBorderClipper) {
        final shape = clipper.shape;
        if (shape is RoundedRectangleBorder) {
          radius = shape.borderRadius.resolve(clipper.textDirection);
        }
      }
    }
    return radius?.topLeft.x;
  } on Object {
    return null;
  }
}
