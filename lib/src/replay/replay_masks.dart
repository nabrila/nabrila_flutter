import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../design_widgets.dart';
import '../masking/list_window.dart';
import '../masking/mask_heroes.dart';
import '../masking/mask_routes.dart';
import '../masking/mask_shape.dart';
import '../masking/mask_touches.dart';
import '../masking/mask_walk.dart';
import '../masking/mask_zones.dart';
import '../masking/surface.dart';
import '../masking/text_shapes.dart';
import '../mask.dart';

/// What a replay frame must cover, found right before the frame is taken.
class MaskScan {
  const MaskScan(this.shapes, {required this.frozen, this.native = const []});

  /// Opaque shapes to paint over private text and images, in the boundary's
  /// logical pixels. The screenshot and the replay paint the same ones.
  final List<MaskShape> shapes;

  /// Native views (maps, web views, players), which Flutter cannot copy:
  /// they come out blank or stale, so the frame marks them as such.
  final List<Rect> native;

  /// True when something private is not painted where its box says, so the
  /// frame is skipped instead of risking a leak: a [SnapshotWidget] shows an
  /// old picture of its child (Android's zoom page transition does this), a
  /// list pulled past its end is stretched, a magnifier repeats part of the
  /// screen, or a hero flies from one page to the next.
  final bool frozen;
}

/// Finds what to hide under [root]: the text and images inside every
/// [NabrilaMask] on screen, the value of every text field, and every text with
/// [maskText] and every image with [maskImages]. See [maskShapes].
///
/// What a mask shows somewhere else is covered too: the menu of a control, a
/// box tied to one inside. With [touches] every mask is covered whole while
/// something in it may be lit.
///
/// The walk is breadth-first over onstage elements only, so routes kept
/// alive behind the current one, `Offstage`, `Visibility(visible: false)`
/// and `Opacity(0)` never add a mask.
///
/// Must run in the same frame as the `toImage` call, with no `await` in
/// between, or the boxes would not match the picture.
MaskScan scanMasks(
  Element root,
  RenderBox rootBox, {
  bool maskText = false,
  bool maskImages = false,
  MaskTouches? touches,
}) {
  final bounds = Offset.zero & rootBox.size;
  final whole = touches?.whole ?? false;
  final heroes = MaskHeroes();
  final shapes = <MaskShape>[];
  final native = <Rect>[];
  var frozen = false;
  var magnified = false;
  final rootSurface = surfaceAfter(root.widget, surfaceBehind(root));

  void visit(
    Element element,
    Color? surface,
    RenderObject? parent,
    Rect? window,
  ) {
    final widget = element.widget;
    if (paintsNothing(widget)) return;
    var (up, seen) = (parent, window);
    if (element is RenderObjectElement) {
      up = element.renderObject;
      seen = windowAt(up, rootBox, parent: parent, window: window);
    }
    if (widget is SnapshotWidget && widget.controller.allowSnapshotting) {
      frozen = true;
    }
    if (widget is RawMagnifier) magnified = true;
    heroes.pass(element, masked: false);
    if (touches != null &&
        element is StatefulElement &&
        element.state is NavigatorState) {
      MaskRoutes.look(element.state as NavigatorState, touches);
    }
    if (MaskRoutes.holds(element) ||
        (widget is CompositedTransformFollower &&
            MaskZones.ties(widget.link))) {
      shapes.addAll(
        paintedShapes(
          element,
          rootBox,
          surface: surface,
          parent: parent,
          window: window,
        ),
      );
      return;
    }
    if (widget is NabrilaMask) {
      shapes.addAll(
        maskShapes(
          element,
          rootBox,
          whole: whole,
          surface: surface,
          knownSurface: true,
          parent: parent,
          window: window,
          heroes: heroes,
        ),
      );
      return;
    }
    if (widget is EditableText) {
      final field = fieldShapes(
        element,
        rootBox,
        surface: surface,
        knownSurface: true,
      );
      for (final shape in field) {
        addThrough(seen, shape, shapes);
      }
      return;
    }
    if ((maskText && widget is RichText) ||
        (maskImages && widget is RawImage)) {
      final leaf = leafShapes(
        element,
        rootBox,
        surface: surface,
        knownSurface: true,
      );
      for (final shape in leaf) {
        addThrough(seen, shape, shapes);
      }
      return;
    }
    if (maskImages) {
      final obj = element.renderObject;
      final decorated =
          hasDecorationImage(inkDecoration(widget)) ||
          (obj is RenderDecoratedBox && hasDecorationImage(obj.decoration));
      if (decorated && obj is RenderBox) {
        final cover = coverOf(obj, rootBox, surface);
        if (cover != null) addThrough(seen, cover, shapes);
      }
    }
    if (isNativeView(widget)) {
      final box = element.renderObject;
      final rect = box is RenderBox ? placeIn(box, rootBox) : null;
      final view = seen?.intersect(bounds) ?? bounds;
      if (rect != null && rect.overlaps(view)) native.add(rect.intersect(view));
      return;
    }
    final nextSurface = surfaceAfter(widget, surface);
    final before = shapes.length;
    element.debugVisitOnstageChildren(
      (child) => visit(child, nextSurface, up, seen),
    );
    // A shader stretches it: the boxes inside know nothing of it.
    final stretched = widget is StretchEffect && widget.stretchStrength != 0;
    if (stretched && shapes.length > before) frozen = true;
  }

  root.visitChildElements((child) => visit(child, rootSurface, rootBox, null));
  // What it magnifies is anywhere on the screen, and it is most often the
  // value of a field.
  if (magnified && shapes.isNotEmpty) frozen = true;
  if (heroes.flying || MaskRoutes.astray) frozen = true;
  return MaskScan(shapes, frozen: frozen, native: native);
}

/// Widgets that show a native view inside the Flutter screen.
bool isNativeView(Widget widget) =>
    widget is AndroidView ||
    widget is UiKitView ||
    widget is AppKitView ||
    widget is PlatformViewLink ||
    widget is HtmlElementView;

/// Native views on screen under [root], for the screenshot.
List<Rect> scanNativeViews(Element root, RenderBox rootBox) =>
    scanMasks(root, rootBox).native;
