import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../design_widgets.dart';
import '../mask.dart';
import 'clip_radius.dart';
import 'list_window.dart';
import 'mask_heroes.dart';
import 'mask_shape.dart';
import 'surface.dart';
import 'text_shapes.dart';

/// Whether [decoration] paints a `DecorationImage` (e.g. `BoxDecoration` or
/// `ShapeDecoration` such as `CircleAvatar`).
bool hasDecorationImage(Decoration? decoration) =>
    (decoration is BoxDecoration && decoration.image != null) ||
    (decoration is ShapeDecoration && decoration.image != null);

/// Widgets whose subtree paints nothing, so nothing in it needs hiding.
/// Note: `Visibility(visible: false)` is intentionally omitted because its
/// `replacement` widget IS painted on screen (while `maintainState` /
/// `maintainSize` already wrap the hidden child in `Offstage` or `Opacity(0)`).
bool paintsNothing(Widget widget) =>
    (widget is Opacity && widget.opacity == 0) ||
    (widget is Offstage && widget.offstage);

/// Shape that covers all of [box], or null when it cannot be placed.
MaskShape? coverOf(RenderBox box, RenderBox boundary, Color? surface) {
  final rect = placeIn(box, boundary, paintedBy(box));
  if (rect == null) return null;
  final clipped = rect.intersect(Offset.zero & boundary.size);
  if (clipped.width <= 0 || clipped.height <= 0) return null;
  return MaskShape(clipped, placeholderOn(surface), clipRadiusOf(box));
}

/// What hides the text field [element] (an `EditableText`): dots over each
/// line of its value, or the whole field when it cannot be measured.
List<MaskShape> fieldShapes(
  Element element,
  RenderBox boundary, {
  Color? surface,
  bool knownSurface = false,
}) {
  final bg = knownSurface ? surface : surfaceBehind(element);
  RenderEditable? editable;
  if (element is StatefulElement && element.state is EditableTextState) {
    editable = (element.state as EditableTextState).renderEditable;
  }
  final shapes = editable == null
      ? null
      : editableShapes(editable, boundary, bg);
  if (shapes != null) return shapes;
  final box = element.renderObject;
  final cover = box is RenderBox ? coverOf(box, boundary, bg) : null;
  return cover == null ? const [] : [cover];
}

/// What hides the text or image of [element] (a `RichText` or `RawImage`)
/// for the replay's `maskAllText` and `maskAllImages`.
List<MaskShape> leafShapes(
  Element element,
  RenderBox boundary, {
  Color? surface,
  bool knownSurface = false,
}) {
  final bg = knownSurface ? surface : surfaceBehind(element);
  final box = element.renderObject;
  if (box is! RenderBox) return const [];
  final shapes = _classify(box, boundary, bg);
  if (shapes != null) return shapes;
  final cover = coverOf(box, boundary, bg);
  return cover == null ? const [] : [cover];
}

/// What hides the inside of the [NabrilaMask] at [element].
///
/// Skeleton mode: dots over every line of text, a placeholder over every
/// image, the whole box of anything not known to be safe. The background,
/// borders and shapes of the layout stay. Solid mode, and any failure while
/// measuring, cover the whole mask.
///
/// [window] is what the lists above leave in view (see [windowAt]), and
/// [parent] the render object above [element]: a shape is cut where the lists
/// cut what it hides. With [whole] any mask is covered as a solid one. The
/// [heroes] in it are noted.
List<MaskShape> maskShapes(
  Element element,
  RenderBox boundary, {
  bool whole = false,
  Color? surface,
  bool knownSurface = false,
  RenderObject? parent,
  Rect? window,
  MaskHeroes? heroes,
}) {
  final mask = element.widget as NabrilaMask;
  final box = element.renderObject;
  if (box is! RenderBox) return const [];
  final bg = knownSurface ? surface : surfaceBehind(element);
  List<MaskShape>? shapes;
  if (!whole && mask.mode == NabrilaMaskMode.skeleton) {
    try {
      shapes = <MaskShape>[];
      final all = _walk(
        element,
        boundary,
        bg,
        parent,
        window,
        shapes,
        heroes,
        isRoot: true,
      );
      if (!all) shapes = null;
    } on Object {
      shapes = null;
    }
  }
  if (shapes != null) return shapes;
  return [
    ?coverOf(box, boundary, bg)?.through(window),
    ...paintedShapes(
      element,
      boundary,
      surface: bg,
      parent: parent,
      window: window,
      heroes: heroes,
      but: box,
    ),
  ];
}

/// Covers whatever is painted in [top]: a menu, whose own box is the screen it
/// opened on. With [but], only what goes out of that box: a badge on a corner,
/// a card moved out of its place.
List<MaskShape> paintedShapes(
  Element top,
  RenderBox boundary, {
  Color? surface,
  RenderObject? parent,
  Rect? window,
  MaskHeroes? heroes,
  RenderBox? but,
}) {
  final shapes = <MaskShape>[];
  final inside = but == null ? null : Offset.zero & but.size;
  void visit(Element element, RenderObject? parent, Rect? window) {
    if (paintsNothing(element.widget)) return;
    heroes?.pass(element, masked: true);
    var (up, seen) = (parent, window);
    if (element is RenderObjectElement) {
      final object = element.renderObject;
      seen = windowAt(object, boundary, parent: parent, window: window);
      up = object;
      if (object is RenderBox && _paintsItself(element.widget, object)) {
        final place = but == null
            ? null
            : placeIn(object, but, paintedBy(object));
        if (place == null || inside?.expandToInclude(place) != inside) {
          final cover = coverOf(object, boundary, surface);
          if (cover != null) addThrough(seen, cover, shapes);
        }
      }
    }
    element.debugVisitOnstageChildren((child) => visit(child, up, seen));
  }

  top.debugVisitOnstageChildren((child) => visit(child, parent, window));
  return shapes;
}

/// Whether [object] may paint something of its own, and not only place or cut
/// what is in it.
bool _paintsItself(Widget widget, RenderBox object) =>
    widget is ColoredBox ||
    object is RenderDecoratedBox ||
    object is RenderPhysicalModel ||
    object is RenderPhysicalShape ||
    (object is RenderCustomPaint &&
        (object.painter != null || object.foregroundPainter != null)) ||
    // The menu of a control is placed by one as large as the screen.
    !(widget is LayoutBuilder ||
        widget is RepaintBoundary ||
        _isSafeLeaf(object));

/// Collects shapes under [element]. False when something could not be
/// measured and the whole mask must be covered instead.
bool _walk(
  Element element,
  RenderBox boundary,
  Color? surface,
  RenderObject? parent,
  Rect? window,
  List<MaskShape> out,
  MaskHeroes? heroes, {
  bool isRoot = false,
}) {
  final widget = element.widget;
  if (!isRoot && paintsNothing(widget)) return true;
  heroes?.pass(element, masked: true);
  final here = surfaceAfter(widget, surface);
  var (up, seen) = (parent, window);
  if (element is RenderObjectElement) {
    up = element.renderObject;
    seen = windowAt(up, boundary, parent: parent, window: window);
  }
  final ink = inkDecoration(widget);
  if (hasDecorationImage(ink)) {
    final box = element.renderObject;
    if (box is! RenderBox) return false;
    final cover = coverOf(box, boundary, here);
    if (cover == null) return false;
    addThrough(seen, cover, out);
  }
  var ok = true;
  if (element is RenderObjectElement && !isRoot) {
    final object = element.renderObject;
    if (object is RenderEditable ||
        object is RenderParagraph ||
        object is RenderImage) {
      final shapes = _classify(object as RenderBox, boundary, here);
      if (shapes == null) return false;
      for (final shape in shapes) {
        addThrough(seen, shape, out);
      }
      return true;
    }
    final decoration = object is RenderDecoratedBox ? object.decoration : null;
    if (object is RenderCustomPaint && !_paintsOnlyShapes(object)) {
      final cover = coverOf(object, boundary, here);
      if (cover == null) return false;
      addThrough(seen, cover, out);
      return true;
    }
    if (hasDecorationImage(decoration)) {
      final cover = coverOf(object as RenderBox, boundary, here);
      if (cover == null) return false;
      addThrough(seen, cover, out);
    } else if (!_hasChildren(object) && !_isSafeLeaf(object)) {
      if (object is! RenderBox) return false;
      final cover = coverOf(object, boundary, here);
      if (cover == null) return false;
      addThrough(seen, cover, out);
    }
  }
  element.debugVisitOnstageChildren((child) {
    if (ok && !_walk(child, boundary, here, up, seen, out, heroes)) ok = false;
  });
  return ok;
}

/// Dots or a placeholder for text and images; null for any other box, or
/// when the box could not be measured (the caller covers it).
List<MaskShape>? _classify(RenderBox box, RenderBox boundary, Color? surface) {
  if (box is RenderEditable) return editableShapes(box, boundary, surface);
  if (box is RenderParagraph) return paragraphShapes(box, boundary, surface);
  if (box is RenderImage) {
    final cover = coverOf(box, boundary, surface);
    return cover == null ? null : [cover];
  }
  return null;
}

/// Painters of Flutter's own Material widgets that only draw the outline of a
/// shape (a card's border, a text field's frame). Matched by name, so under
/// `--obfuscate` they are not recognized and the `CustomPaint` is covered.
const _shapePainters = {'_ShapeBorderPainter', '_BorderPainter'};

bool _paintsOnlyShapes(RenderCustomPaint object) =>
    (object.painter == null ||
        _shapePainters.contains(object.painter.runtimeType.toString())) &&
    (object.foregroundPainter == null ||
        _shapePainters.contains(
          object.foregroundPainter.runtimeType.toString(),
        ));

bool _hasChildren(RenderObject? object) {
  var any = false;
  object?.visitChildren((_) => any = true);
  return any;
}

/// Leaf render objects that paint nothing private by themselves.
bool _isSafeLeaf(RenderObject? object) =>
    object is RenderCustomPaint ||
    object is RenderConstrainedBox ||
    object is RenderLimitedBox ||
    object is RenderShiftedBox ||
    object is RenderFlex ||
    object is RenderStack ||
    object is RenderWrap ||
    object is RenderDecoratedBox ||
    object is RenderPhysicalModel ||
    object is RenderPhysicalShape ||
    object is RenderProxyBoxWithHitTestBehavior ||
    object is RenderOffstage ||
    object is RenderOpacity ||
    object is RenderAnimatedOpacity ||
    object is RenderTransform ||
    object is RenderIgnorePointer ||
    object is RenderAbsorbPointer ||
    object is RenderSemanticsAnnotations ||
    object is RenderClipRect ||
    object is RenderClipRRect ||
    object is RenderClipPath ||
    object is RenderClipOval;
