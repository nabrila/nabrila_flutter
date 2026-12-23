import 'package:flutter/widgets.dart';

/// The heroes of the app, as one walk over it finds them.
///
/// A `Hero` on its way to another page is drawn over both, out of the mask
/// around it, and it leaves an empty place in each.
class MaskHeroes {
  final Set<Object> _away = {};
  final Set<Object> _landed = {};

  void pass(Element element, {required bool masked}) {
    final widget = element.widget;
    if (widget is! Hero) return;
    if (_isHome(element, widget.child)) {
      _landed.add(widget.tag);
    } else if (masked) {
      _away.add(widget.tag);
    }
  }

  /// Whether one that belongs in a mask is in the air. One that landed leaves
  /// its place empty on the page below: it is not.
  bool get flying => _away.any((tag) => !_landed.contains(tag));

  /// Whether [hero] shows its [child] in its own place. A few widgets of
  /// Flutter's are between the two.
  static bool _isHome(Element hero, Widget child) {
    var home = false;
    void look(Element element, int depth) {
      if (home || depth == 0) return;
      home = identical(element.widget, child);
      if (!home) {
        element.debugVisitOnstageChildren((next) => look(next, depth - 1));
      }
    }

    hero.debugVisitOnstageChildren((next) => look(next, 8));
    return home;
  }
}
