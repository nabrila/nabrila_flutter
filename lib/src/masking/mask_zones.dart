import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../mask.dart' show NabrilaMask, NabrilaMaskMode;
import '../route_discovery.dart' show topRoute;
import 'mask_routes.dart';
import 'text_shapes.dart' show placeIn;

/// The masks the app has in its tree, and whether a finger is on one.
///
/// It goes by where each mask is on the screen and not by what a touch hits:
/// a finger may come in from outside, a mask may appear below it, and a
/// see-through layer over a mask takes the touch in its place. All of them
/// would draw the pattern, or type the PIN, that the mask is there to hide.
abstract final class MaskZones {
  static final Set<Element> _masks = Set.identity();

  /// Where each one was in the last frame, so a finger on the move looks for
  /// them once per frame and not once per touch.
  static List<(Element, Rect)>? _places;
  static Duration? _frame;
  static RenderBox? _root;

  static void add(Element mask) {
    _masks.add(mask);
    _places = null;
  }

  static void remove(Element mask) {
    _masks.remove(mask);
    _places = null;
  }

  /// Whether [spot], in the pixels of [root], is on a mask the person can
  /// reach right now.
  static bool cover(Offset spot, RenderBox root) {
    if (_masks.isEmpty) return false;
    if (MaskRoutes.menuOpen) return true;
    final frame = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    var places = _places;
    if (places == null || _frame != frame || !identical(_root, root)) {
      _frame = frame;
      _root = root;
      places = _places = [
        for (final mask in _masks)
          if (mask.renderObject case final RenderBox box)
            if (placeIn(box, root) case final rect?) (mask, rect),
      ];
    }
    return places.any(
      (place) =>
          place.$2.contains(spot) &&
          _shows(place.$1.renderObject!, spot, root) &&
          _withinReach(place.$1),
    );
  }

  /// Whether the screen on view has any mask.
  static bool get anyOnStage => _masks.any(_onStage);

  /// Whether the box that [link] ties to another one is inside a mask: the
  /// list of a hand-made drop-down hangs from it, out of the mask.
  static bool ties(LayerLink link) {
    var found = false;
    void visit(Element element) {
      if (found) return;
      final widget = element.widget;
      found =
          widget is CompositedTransformTarget && identical(widget.link, link);
      element.visitChildElements(visit);
    }

    for (final mask in _masks) {
      if (!found) visit(mask);
    }
    return found;
  }

  /// Whether a picture of [root] taken now may show the background of a mask.
  /// One that is covered whole shows nothing.
  static bool inView(RenderBox root) => _masks.any((mask) {
    final widget = mask.widget;
    if (widget is! NabrilaMask || widget.mode == NabrilaMaskMode.solid) {
      return false;
    }
    final box = mask.renderObject;
    final place = box is RenderBox ? placeIn(box, root) : null;
    return place != null &&
        place.overlaps(Offset.zero & root.size) &&
        _onStage(mask);
  });

  /// Whether [mask] still shows at [spot]: a list or a card may cut it there,
  /// as when it slid under the bar at the top.
  static bool _shows(RenderObject mask, Offset spot, RenderBox root) {
    var child = mask;
    for (var up = mask.parent; up != null; up = up.parent) {
      final clip = up.describeApproximatePaintClip(child);
      if (clip != null) {
        final shown = MatrixUtils.transformRect(up.getTransformTo(root), clip);
        if (!shown.contains(spot)) return false;
      }
      if (identical(up, root)) break;
      child = up;
    }
    return true;
  }

  /// Whether [mask] is on stage with no page, sheet or dialog over it: what
  /// the person does on a dialog says nothing of the pad behind it.
  static bool _withinReach(Element mask) => _onStage(mask, onTop: true);

  static bool _onStage(Element mask, {bool onTop = false}) {
    final path = <Element>[mask];
    var staged = true;
    mask.visitAncestorElements((up) {
      final child = path.last;
      staged = false;
      up.debugVisitOnstageChildren((other) {
        if (identical(other, child)) staged = true;
      });
      if (onTop && up is StatefulElement && up.state is NavigatorState) {
        final top = topRoute(up.state as NavigatorState);
        final page = top is ModalRoute ? top.subtreeContext : null;
        if (page is Element && !path.contains(page) && !_isOver(path, page)) {
          staged = false;
        }
      }
      path.add(up);
      return staged;
    });
    return staged;
  }

  /// Whether what [path] goes up from is drawn over [page]: a keyboard of the
  /// app's own, say, that lives in the overlay and not in a page.
  static bool _isOver(List<Element> path, Element page) {
    var under = page;
    var over = false;
    page.visitAncestorElements((up) {
      final at = path.indexOf(up);
      if (at < 0) {
        under = up;
        return true;
      }
      // They part ways here, and what comes later is drawn on top.
      var passed = false;
      up.visitChildren((child) {
        if (identical(child, under)) passed = true;
        if (at > 0 && identical(child, path[at - 1])) over = passed;
      });
      return false;
    });
    return over;
  }
}
