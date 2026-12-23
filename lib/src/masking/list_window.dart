import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show RenderTwoDimensionalViewport;

import 'text_shapes.dart' show placeIn;

/// What the lists around [object], and [object] itself when it is one, leave
/// in view of what is in it: a rectangle in the logical pixels of [boundary],
/// or null when none of them cuts.
///
/// A row that went under the bar at the top is still in the tree, and the list
/// cuts it at its edge. Its mask has to be cut at the same place, or it would
/// be painted over the bar.
///
/// A walk of the tree calls it at each render object with the one it came
/// from, [parent], and the [window] that one had.
Rect? windowAt(
  RenderObject object,
  RenderBox boundary, {
  required RenderObject? parent,
  required Rect? window,
}) {
  // A menu or a tooltip is in the tree below its button and is painted
  // somewhere else, where no list cuts it.
  final around = identical(object.parent, parent)
      ? window
      : _around(object, boundary);
  if (object is! RenderAbstractViewport) return around;
  return _narrower(around, _cut(object, boundary));
}

Rect? _narrower(Rect? a, Rect? b) =>
    a == null || b == null ? a ?? b : a.intersect(b);

Rect? _around(RenderObject object, RenderBox boundary) {
  Rect? window;
  for (var up = object.parent; up != null; up = up.parent) {
    if (identical(up, boundary)) break;
    if (up is RenderAbstractViewport) {
      window = _narrower(window, _cut(up, boundary));
    }
  }
  return window;
}

/// Where [list] cuts its rows. Null when it may not: a mask painted where
/// nothing shows is ugly, and one cut where something does is a leak.
Rect? _cut(RenderObject list, RenderBox boundary) {
  if (list is! RenderBox || !list.hasSize) return null;
  final bool cuts;
  if (list is RenderViewportBase) {
    // Not `describeApproximatePaintClip`: it leaves out what is under a
    // pinned header, which a see-through one still shows.
    // ignore: invalid_use_of_protected_member
    cuts = list.clipBehavior != Clip.none && list.hasVisualOverflow;
  } else if (list is RenderTwoDimensionalViewport ||
      list is RenderListWheelViewport) {
    // These two say they cut when they may not.
    cuts = false;
  } else {
    RenderObject? child;
    list.visitChildren((first) => child ??= first);
    cuts = child != null && list.describeApproximatePaintClip(child!) != null;
  }
  return cuts ? placeIn(list, boundary) : null;
}
