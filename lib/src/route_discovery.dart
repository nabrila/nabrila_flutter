import 'dart:async';

import 'package:flutter/widgets.dart';

import 'guard.dart';
import 'masking/mask_routes.dart';
import 'navigation.dart';
import 'runtime.dart';

typedef _Link = ({NavigatorState navigator, Route<dynamic> top});

/// Finds the screen on view without a `NavigatorObserver`, so the app does
/// not have to pass one.
///
/// After a frame it looks for the app's first visible `Navigator` below
/// [root] (go_router, auto_route and `Navigator` 1.0 all build one), takes
/// its top route, and goes on inside that route for a nested navigator (a
/// shell's tabs), skipping what is hidden (`Offstage`, a disabled
/// `TickerMode`, an invisible `Visibility`, the tabs behind the one on view of
/// an `IndexedStack` or a `PageView`): the last route of that chain is the
/// screen. When the screen changes it records it through a
/// [NabrilaNavigatorObserver] of its own, with the same names.
///
/// Every frame it only asks the navigators of the last chain for their top
/// route; the whole walk runs right after a frame when one of them changed,
/// and between frames after a tap (a tab switch changes what is visible,
/// not the routes) and once a second while frames are drawn. A walk visits
/// the elements down to the screen's navigators and the screen itself,
/// never the pages covered below it. A navigator the app already gave
/// `Nabrila.navigatorObserver` is recorded by it: a screen it just recorded
/// is not recorded again.
class RouteDiscovery {
  RouteDiscovery(this._root, {this.onSwitch, this.onSwap});

  final BuildContext? Function() _root;

  /// The top route of a navigator on view changed, right after the first
  /// frame of its transition.
  final void Function(Route<dynamic> was, Route<dynamic> now)? onSwitch;

  /// Another navigator took the place of the one on view (a tab): whatever
  /// was sliding in the first one is not on screen any more.
  final void Function()? onSwap;
  final NabrilaNavigatorObserver _observer = NabrilaNavigatorObserver();
  final Expando<bool> _seen = Expando('nabrila-seen');
  final Stopwatch _sinceScan = Stopwatch();
  List<_Link> _chain = const [];
  bool _queued = false;
  bool _poked = false;
  Timer? _soon;
  Timer? _settle;

  /// The top route of each navigator on view, outermost first.
  Iterable<Route<dynamic>> get tops => _chain.map((link) => link.top);

  static const Duration _rescanEvery = Duration(seconds: 1);

  /// About how long a page transition lasts: a tab the app switches after
  /// an animation or an `await` is visible by then.
  static const Duration _settleAfterTap = Duration(milliseconds: 400);

  static RouteDiscovery? _active;
  static WidgetsBinding? _hooked;

  /// Starts watching, now and after every frame. A frame callback cannot be
  /// removed, so one is added per binding and calls the discovery of the
  /// moment.
  void attach() {
    _active = this;
    final binding = WidgetsBinding.instance;
    if (!identical(_hooked, binding)) {
      _hooked = binding;
      binding.addPersistentFrameCallback((_) {
        if (_active == null) return;
        binding.addPostFrameCallback(
          (_) => SdkGuard.run('routes.frame', () => _active?._afterFrame()),
          debugLabel: 'nabrila.routes',
        );
      });
    }
    SdkGuard.run('routes.attach', () => check(force: true));
  }

  void detach() {
    _settle?.cancel();
    _soon?.cancel();
    _queued = false;
    if (identical(_active, this)) _active = null;
  }

  void _afterFrame() {
    if (_poked) {
      _poked = false;
      _scanSoon();
    }
    check();
  }

  /// A tap may switch a tab: look now, again once the picture that answers it
  /// is out (a tab that was kept alive shows up there and in no route), and
  /// once more when a transition would have ended.
  void poke() {
    _poked = true;
    _scanSoon();
    _settle?.cancel();
    _settle = Timer(_settleAfterTap, _scanSoon);
  }

  /// A whole walk on its own turn of the event loop, between frames, not
  /// inside one.
  void _scanSoon() {
    if (_queued) return;
    _queued = true;
    _soon = Timer(Duration.zero, () {
      _queued = false;
      SdkGuard.run('routes.soon', () {
        if (identical(_active, this)) check(force: true);
      });
    });
  }

  /// Looks for the screen on view and records it when it changed.
  @visibleForTesting
  void check({bool force = false}) {
    final root = _root();
    if (root is! Element || !root.mounted) return;
    // An app with no navigator at all is looked at once a second only.
    if (force || !_sinceScan.isRunning || _changed()) {
      _scan(root, afterFrame: !force);
    } else if (_sinceScan.elapsed >= _rescanEvery) {
      _scanSoon();
    }
  }

  bool _changed() {
    for (final link in _chain) {
      if (!link.navigator.mounted) return true;
      if (!identical(topRoute(link.navigator), link.top)) return true;
    }
    return false;
  }

  void _scan(Element root, {required bool afterFrame}) {
    _sinceScan
      ..reset()
      ..start();
    final chain = <_Link>[];
    Element? from = root;
    while (from != null && chain.length < 8) {
      final navigator = _firstVisibleNavigator(from);
      if (navigator == null) break;
      final top = topRoute(navigator);
      if (top == null) break;
      chain.add((navigator: navigator, top: top));
      final inside = top is ModalRoute ? top.subtreeContext : null;
      from = inside is Element && inside.mounted ? inside : null;
    }
    final before = _chain;
    _chain = chain;
    if (chain.isEmpty) return;
    final touches = NabrilaRuntime.current?.touches;
    if (touches != null) {
      for (final link in chain) {
        MaskRoutes.look(link.navigator, touches);
      }
    }
    final now = chain.last.top;
    final was = before.isEmpty ? null : before.last.top;
    if (!identical(now, was)) {
      _observer.painted = _isPainted(now, before, chain, afterFrame);
      _report(was, now, before, chain);
    }
    _tellSwitch(before, chain);
    for (final link in chain) {
      _seen[link.top] = true;
    }
  }

  /// Whether the last frame already shows [now]. Right after a tap it does
  /// not: every navigator on view is asked after each frame, so one that has
  /// another route on top between two of them waits for the next to show it.
  /// What only a walk finds (a tab) may have been there for a while.
  static bool _isPainted(
    Route<dynamic> now,
    List<_Link> before,
    List<_Link> after,
    bool afterFrame,
  ) {
    if (now is ModalRoute && now.subtreeContext == null) return false;
    if (afterFrame) return true;
    for (var i = 0; i < before.length && i < after.length; i++) {
      if (!identical(before[i].navigator, after[i].navigator)) return true;
      if (!identical(before[i].top, after[i].top)) return false;
    }
    return true;
  }

  /// The outermost navigator whose top route changed is the one that moves.
  /// Another navigator in its place (a tab) appears at once: nothing slides.
  void _tellSwitch(List<_Link> before, List<_Link> after) {
    for (var i = 0; i < before.length && i < after.length; i++) {
      if (!identical(before[i].navigator, after[i].navigator)) {
        onSwap?.call();
        return;
      }
      if (identical(before[i].top, after[i].top)) continue;
      onSwitch?.call(before[i].top, after[i].top);
      return;
    }
  }

  void _report(
    Route<dynamic>? was,
    Route<dynamic> now,
    List<_Link> before,
    List<_Link> after,
  ) {
    final runtime = NabrilaRuntime.current;
    if (runtime == null) return;
    // The app's own observer already recorded this screen.
    final observed = [
      ...before,
      ...after,
    ].any((link) => _observes(link.navigator));
    if (observed &&
        NabrilaNavigatorObserver.labelOf(now) == runtime.activeRoute) {
      return;
    }
    if (was == null || was.isActive) {
      _observer.didPush(now, was);
    } else if (_seen[now] == true) {
      _observer.didPop(was, now);
    } else {
      _observer.didReplace(newRoute: now, oldRoute: was);
    }
  }

  static bool _observes(NavigatorState navigator) =>
      navigator.mounted &&
      navigator.widget.observers.any((o) => o is NabrilaNavigatorObserver);

  /// The first navigator below [from] that is not hidden, in tree order.
  static NavigatorState? _firstVisibleNavigator(Element from) {
    final stack = <Element>[];
    // Children go in reversed, so the first child comes out first.
    void push(Element parent) {
      final children = <Element>[];
      try {
        // Without the tabs that are kept behind the one on view.
        parent.debugVisitOnstageChildren(children.add);
      } on Object {
        // It has not been laid out yet.
        children.clear();
        parent.visitChildElements(children.add);
      }
      stack.addAll(children.reversed);
    }

    push(from);
    while (stack.isNotEmpty) {
      final element = stack.removeLast();
      if (element is StatefulElement && element.state is NavigatorState) {
        return element.state as NavigatorState;
      }
      if (!_hides(element.widget)) push(element);
    }
    return null;
  }

  static bool _hides(Widget widget) =>
      (widget is Offstage && widget.offstage) ||
      (widget is TickerMode && !widget.enabled) ||
      (widget is Visibility && !widget.visible);
}

/// The route on top of [navigator], read without changing it: `popUntil`
/// asks the predicate about the top route first, and a predicate that
/// answers true pops nothing.
Route<dynamic>? topRoute(NavigatorState navigator) {
  if (!navigator.mounted) return null;
  Route<dynamic>? top;
  try {
    navigator.popUntil((route) {
      top = route;
      return true;
    });
  } on Object {
    return null;
  }
  return top;
}
