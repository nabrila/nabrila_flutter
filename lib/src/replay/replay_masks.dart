import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../design_widgets.dart';
import '../masking/mask_shape.dart';
import '../masking/mask_walk.dart';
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

  /// True when a [SnapshotWidget] is showing an old picture of its child
  /// (Android's zoom page transition does this): its content is not where it
  /// was painted, so the frame is skipped instead of risking a leak.
  final bool frozen;
}

/// Finds what to hide under [root]: the text and images inside every
/// [NabrilaMask] on screen, the value of every text field, and every text with
/// [maskText] and every image with [maskImages]. See [maskShapes].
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
}) {
  final bounds = Offset.zero & rootBox.size;
  final shapes = <MaskShape>[];
  final native = <Rect>[];
  var frozen = false;
  final rootSurface = surfaceAfter(root.widget, surfaceBehind(root));

  void visit(Element element, Color? surface) {
    final widget = element.widget;
    if (paintsNothing(widget)) return;
    if (widget is SnapshotWidget && widget.controller.allowSnapshotting) {
      frozen = true;
    }
    if (widget is NabrilaMask) {
      shapes.addAll(
        maskShapes(element, rootBox, surface: surface, knownSurface: true),
      );
      return;
    }
    if (widget is EditableText) {
      shapes.addAll(
        fieldShapes(element, rootBox, surface: surface, knownSurface: true),
      );
      return;
    }
    if ((maskText && widget is RichText) ||
        (maskImages && widget is RawImage)) {
      shapes.addAll(
        leafShapes(element, rootBox, surface: surface, knownSurface: true),
      );
      return;
    }
    if (maskImages) {
      final obj = element.renderObject;
      final decorated =
          hasDecorationImage(inkDecoration(widget)) ||
          (obj is RenderDecoratedBox && hasDecorationImage(obj.decoration));
      if (decorated && obj is RenderBox) {
        final cover = coverOf(obj, rootBox, surface);
        if (cover != null) shapes.add(cover);
      }
    }
    if (isNativeView(widget)) {
      final box = element.renderObject;
      final rect = box is RenderBox ? placeIn(box, rootBox) : null;
      if (rect != null && rect.overlaps(bounds)) {
        native.add(rect.intersect(bounds));
      }
      return;
    }
    final nextSurface = surfaceAfter(widget, surface);
    element.debugVisitOnstageChildren((child) => visit(child, nextSurface));
  }

  root.visitChildElements((child) => visit(child, rootSurface));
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
