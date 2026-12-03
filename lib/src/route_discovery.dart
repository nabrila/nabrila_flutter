import 'dart:async';

import 'package:flutter/widgets.dart';

import 'guard.dart';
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
/// `TickerMode`, an invisible `Visibility`): the last route of that chain
/// is the screen. When the screen changes it records it through a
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
  RouteDiscovery(this._root);

  final BuildContext? Function() _root;
  final NabrilaNavigatorObserver _observer = NabrilaNavigatorObserver();
  final Expando<bool> _seen = Expando('nabrila-seen');
  final Stopwatch _sinceScan = Stopwatch();
  List<_Link> _chain = const [];
  bool _queued = false;
  Timer? _settle;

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
          (_) => SdkGuard.run('routes.frame', () => _active?.check()),
          debugLabel: 'nabrila.routes',
        );
      });
    }
    SdkGuard.run('routes.attach', () => check(force: true));
  }

  void detach() {
    _settle?.cancel();
    if (identical(_active, this)) _active = null;
  }

  /// A tap may switch a tab: look again once the frame is out and once more
  /// when a transition would have ended.
  void poke() {
    _scanSoon();
    _settle?.cancel();
    _settle = Timer(_settleAfterTap, _scanSoon);
  }

  /// A whole walk on its own turn of the event loop, between frames, not
  /// inside one.
  void _scanSoon() {
    if (_queued) return;
    _queued = true;
    Timer.run(() {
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
      _scan(root);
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

  void _scan(Element root) {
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
    final now = chain.last.top;
    final was = before.isEmpty ? null : before.last.top;
    if (!identical(now, was)) _report(was, now, before, chain);
    for (final link in chain) {
      _seen[link.top] = true;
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
      parent.visitChildElements(children.add);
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
@visibleForTesting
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
