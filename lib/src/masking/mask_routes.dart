import 'package:flutter/widgets.dart';

import '../design_widgets.dart' show isDialogOrSheet;
import '../route_discovery.dart' show topRoute;
import 'mask_touches.dart';
import 'mask_zones.dart';

/// The routes that something inside a mask opened.
///
/// Flutter shows the menu of a `DropdownButton` or a `PopupMenuButton` in a
/// route of its own, out of the mask around the control, though in the code of
/// the app one is inside the other: the menu is as private as the mask. A
/// page, a dialog or a sheet is a screen the app builds apart and masks on its
/// own, but on its way in and out it may carry what was touched.
abstract final class MaskRoutes {
  /// The routes seen so far, whoever opened them.
  static final Expando<bool> _known = Expando('nabrila-route');
  static final List<ModalRoute<dynamic>> _menus = [];
  static final List<ModalRoute<dynamic>> _screens = [];

  /// Finds out who opened the route on top of [navigator], if it is new. To be
  /// asked before the next touch is noted: the last one is what opened it.
  static void look(NavigatorState navigator, MaskTouches touches) {
    final top = topRoute(navigator);
    if (top is! ModalRoute || _known[top] != null) return;
    _known[top] = true;
    // With no finger near, it was a keyboard, a screen reader or the app.
    if (!(touches.opens ?? MaskZones.anyOnStage)) return;
    final menu = top is PopupRoute && !isDialogOrSheet(top);
    (menu ? _menus : _screens).add(top);
  }

  /// Whether [element] holds a private menu.
  static bool holds(Element element) =>
      _menus.isNotEmpty &&
      _menus.any((menu) => identical(menu.subtreeContext, element));

  /// Whether a private menu is open. It takes every touch while it is.
  static bool get menuOpen =>
      _menus.isNotEmpty && _menus.any((menu) => menu.isActive);

  /// Whether something private is where no box tells: a menu that Flutter does
  /// not build as a page, or a screen that is still coming or going.
  static bool get astray {
    _forget(_menus);
    _forget(_screens);
    return _menus.any((menu) => !_mounted(menu)) || _screens.any(_moves);
  }

  static void _forget(List<ModalRoute<dynamic>> routes) => routes.removeWhere(
    (route) => !route.isActive && !_moves(route) && !_mounted(route),
  );

  static bool _moves(ModalRoute<dynamic> route) =>
      route.animation?.status.isAnimating ?? false;

  static bool _mounted(ModalRoute<dynamic> route) =>
      route.subtreeContext?.mounted ?? false;
}
