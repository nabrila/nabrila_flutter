import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Lengths of the movement go as parts of the screen, so a tablet and a
/// phone read the same: 10000 is its whole width (x) or height (y).
const int screenUnits = 10000;

/// Scale and opacity: 1000 is the real size, or fully opaque.
const int partUnits = 1000;

/// Far past any list: a length the numbers of a report cannot tell apart.
const double _farthest = 1e12;

/// [length] as a part of [whole]. A list sent to the end of the world
/// (`jumpTo(double.maxFinite)`) stays a number.
int unitsOf(double length, double whole) {
  final units = whole <= 0 ? 0.0 : length / whole * screenUnits;
  return units.isNaN ? 0 : units.clamp(-_farthest, _farthest).round();
}

/// The box of a scrollable or of what slides, as `[x, y, width, height]`.
List<int> boxUnits(Rect rect, Size screen) => [
  unitsOf(rect.left, screen.width),
  unitsOf(rect.top, screen.height),
  unitsOf(rect.width, screen.width),
  unitsOf(rect.height, screen.height),
];

/// The part of [box] on view, in the pixels of [root]: without what falls out
/// of the screen or is cut by something around it, like the end of the list it
/// is in. Null while there is none, or in another window of the app.
Rect? shownOf(RenderBox box, RenderBox root) {
  RenderObject? up = box;
  while (up != null && !identical(up, root)) {
    up = up.parent;
  }
  if (up == null) return null;
  var shown = Offset.zero & root.size;
  void cut(RenderObject by, Rect edges) => shown = shown.intersect(
    MatrixUtils.transformRect(by.getTransformTo(root), edges),
  );
  cut(box, Offset.zero & box.size);
  RenderObject child = box;
  for (var up = box.parent; up != null && child != root; up = up.parent) {
    final edges = up.describeApproximatePaintClip(child);
    if (edges != null) cut(up, edges);
    child = up;
  }
  return shown.isFinite && !shown.isEmpty ? shown : null;
}

/// Where [box] is painted right now inside [root]: `[x, y, scale, opacity]`
/// of its top left corner. It reads the transforms and opacities the
/// transition itself set, so any transition is measured, not guessed.
List<int>? placeOf(RenderBox box, RenderBox root) {
  if (!box.attached || !box.hasSize || !root.hasSize || box.size.isEmpty) {
    return null;
  }
  final transform = box.getTransformTo(root);
  final corner = MatrixUtils.transformPoint(transform, Offset.zero);
  final side = MatrixUtils.transformPoint(transform, Offset(box.size.width, 0));
  if (!corner.isFinite || !side.isFinite) return null;
  var opacity = 1.0;
  RenderObject? node = box.parent;
  while (node != null && !identical(node, root)) {
    if (node is RenderAnimatedOpacity) opacity *= node.opacity.value;
    if (node is RenderOpacity) opacity *= node.opacity;
    node = node.parent;
  }
  return [
    unitsOf(corner.dx, root.size.width),
    unitsOf(corner.dy, root.size.height),
    ((side - corner).distance / box.size.width * partUnits).round(),
    (opacity * partUnits).round(),
  ];
}

/// What moves when [route] comes or goes: its whole page or, for a sheet or
/// a dialog (a route that lets the one below show), the first box inside it
/// that is smaller than the screen and is not just what centers it there.
RenderBox? movingBoxOf(ModalRoute<dynamic> route) {
  final page = route.subtreeContext?.findRenderObject();
  if (page is! RenderBox || !page.attached || !page.hasSize) return null;
  if (route.opaque) return page;
  final full = page.size;
  RenderObject node = page;
  for (var depth = 0; depth < 80; depth++) {
    if (node is RenderBox &&
        node.hasSize &&
        node.size.shortestSide >= 24 &&
        (node.size.width < full.width - 1 ||
            node.size.height < full.height - 1) &&
        !_onlyPlaces(node)) {
      return node;
    }
    RenderObject? only;
    var children = 0;
    node.visitChildren((child) {
      only = child;
      children++;
    });
    if (children != 1) break;
    node = only!;
  }
  return page;
}

/// Whether [box] is empty space around its child: a padding or a `Center`.
bool _onlyPlaces(RenderBox box) {
  if (box is! RenderShiftedBox) return false;
  final child = box.child;
  return child != null && child.hasSize && child.size != box.size;
}

/// How dark the barrier behind [route] is right now, 0 to [partUnits].
int barrierOf(ModalRoute<dynamic> route) {
  final color = route.barrierColor;
  final value = route.animation?.value;
  if (color == null || value == null) return 0;
  final shown = route.barrierCurve.transform(value.clamp(0.0, 1.0));
  return (color.a * shown * partUnits).round();
}
