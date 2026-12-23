import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/route_discovery.dart';
import 'package:nabrila/src/runtime.dart';

/// The app's tree under a key, as `NabrilaScope` holds it.
final GlobalKey _root = GlobalKey();

Widget _wrap(Widget app) => KeyedSubtree(key: _root, child: app);

Future<Directory?> _noDisk() async => null;

void main() {
  late NabrilaRuntime runtime;
  late RouteDiscovery discovery;

  setUp(() {
    runtime = NabrilaRuntime(appKey: 'nbr_test', storageDir: _noDisk);
    Nabrila.debugSetRuntime(runtime);
    discovery = RouteDiscovery(() => _root.currentContext);
  });
  tearDown(() {
    discovery.detach();
    Nabrila.debugSetRuntime(null);
  });

  List<String> routes() => [
    for (final e in runtime.buffer.toJson())
      if (e['kind'] == 'navigation') '${e['action']} ${e['toRoute']}',
  ];

  testWidgets('Navigator 1.0 without an observer: push, dialog and pop', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _wrap(
        MaterialApp(
          navigatorKey: nav,
          initialRoute: '/home',
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => Text('${settings.name}'),
          ),
        ),
      ),
    );
    discovery.attach();
    unawaited(nav.currentState!.pushNamed('/details?id=7#token=x'));
    await tester.pumpAndSettle();
    unawaited(
      showDialog<void>(
        context: nav.currentContext!,
        builder: (_) => const Text('Sure?'),
      ),
    );
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(routes(), [
      'push /home',
      'push /details',
      'push DialogRoute',
      'pop /details',
      'pop /home',
    ]);
    expect(runtime.activeRoute, '/home');
  });

  testWidgets('reading the top route never pops it', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        initialRoute: '/a',
        routes: {'/a': (_) => const Text('A'), '/b': (_) => const Text('B')},
      ),
    );
    unawaited(nav.currentState!.pushNamed('/b'));
    await tester.pumpAndSettle();
    expect(topRoute(nav.currentState!)?.settings.name, '/b');
    await tester.pump();
    expect(find.text('B'), findsOneWidget);
    expect(nav.currentState!.canPop(), isTrue);
  });

  testWidgets('go_router without an observer: go, push, pop and shell tabs', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) => Scaffold(
            body: shell,
            bottomNavigationBar: Row(
              children: [
                TextButton(
                  onPressed: () => shell.goBranch(0),
                  child: const Text('tab home'),
                ),
                TextButton(
                  onPressed: () => shell.goBranch(1),
                  child: const Text('tab cart'),
                ),
              ],
            ),
          ),
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(path: '/home', builder: (_, _) => const Text('Home')),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(path: '/cart', builder: (_, _) => const Text('Cart')),
              ],
            ),
          ],
        ),
        GoRoute(
          path: '/product/:id',
          builder: (_, state) => Text('Product ${state.pathParameters['id']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(_wrap(MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    discovery.attach();

    // A tab switch changes what is visible, not any route.
    await tester.tap(find.text('tab cart'));
    discovery.poke();
    await tester.pumpAndSettle();
    await tester.tap(find.text('tab home'));
    discovery.poke();
    await tester.pumpAndSettle();
    unawaited(router.push('/product/7?ref=mail'));
    await tester.pumpAndSettle();
    router.pop();
    await tester.pumpAndSettle();
    expect(routes(), [
      'push /home',
      'push /cart',
      'push /home',
      'push /product/:id',
      'pop /home',
    ]);
    expect(routes().join(), isNot(contains('ref=mail')));
  });

  testWidgets('a navigator with the app observer is not recorded twice', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _wrap(
        MaterialApp(
          navigatorKey: nav,
          navigatorObservers: [Nabrila.navigatorObserver],
          initialRoute: '/home',
          routes: {
            '/home': (_) => const Text('Home'),
            '/details': (_) => const Text('Details'),
          },
        ),
      ),
    );
    discovery.attach();
    unawaited(nav.currentState!.pushNamed('/details'));
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(routes(), ['push /home', 'push /details', 'pop /home']);
  });

  testWidgets('NabrilaScope finds the screens of an app with no observer', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          navigatorKey: nav,
          initialRoute: '/home',
          routes: {
            '/home': (_) => const Text('Home'),
            '/details': (_) => const Text('Details'),
          },
        ),
      ),
    );
    // The scope starts what can wait after the first frame.
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && routes().isEmpty; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    unawaited(nav.currentState!.pushNamed('/details'));
    await tester.pumpAndSettle();
    expect(routes(), ['push /home', 'push /details']);
    expect(runtime.activeRoute, '/details');
    runtime.delivery.dispose();
  });

  // The tabs that keep their state change no route: only the picture that
  // answers the tap shows another one.
  for (final MapEntry(key: how, value: stage) in _stages.entries) {
    testWidgets('a kept tab is found with the picture that shows it: $how', (
      tester,
    ) async {
      final tabs = GlobalKey<_TabsState>();
      await tester.pumpWidget(
        NabrilaScope(
          child: MaterialApp(home: _Tabs(stage, key: tabs)),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.idle();
      expect(runtime.activeRoute, '/tab0');
      for (final to in const [1, 0, 2]) {
        await tester.tap(find.text('Go to $to'));
        // The picture that answers, and the walk that follows it.
        await tester.pump();
        await tester.idle();
        expect(runtime.activeRoute, '/tab$to');
        await tester.pump(const Duration(seconds: 2));
        await tester.idle();
        expect(runtime.activeRoute, '/tab$to', reason: 'and it stays');
      }
      expect(routes(), hasLength(4));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('with the SDK off nothing is recorded', (tester) async {
    Nabrila.debugSetRuntime(null);
    await tester.pumpWidget(_wrap(MaterialApp(home: const Text('Home'))));
    discovery.attach();
    await tester.pumpAndSettle();
    expect(runtime.buffer.toJson(), isEmpty);
  });
}

typedef _Stage = Widget Function(int on, List<Widget> pages, PageController at);

final Map<String, _Stage> _stages = {
  'IndexedStack': (on, pages, _) => IndexedStack(index: on, children: pages),
  'PageView': (_, pages, at) => PageView(
    controller: at,
    physics: const NeverScrollableScrollPhysics(),
    children: pages,
  ),
  'Offstage and TickerMode': (on, pages, _) => Stack(
    children: [
      for (final (i, page) in pages.indexed)
        Offstage(
          offstage: i != on,
          child: TickerMode(enabled: i == on, child: page),
        ),
    ],
  ),
};

/// Three tabs with a navigator each, all of them kept, put on view by [stage].
class _Tabs extends StatefulWidget {
  const _Tabs(this.stage, {super.key});

  final _Stage stage;

  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final PageController _at = PageController();
  int _on = 0;

  late final List<Widget> _pages = [
    for (var i = 0; i < 3; i++)
      _Kept(
        child: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            settings: RouteSettings(name: '/tab$i'),
            builder: (_) => Text('Tab $i'),
          ),
        ),
      ),
  ];

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(child: widget.stage(_on, _pages, _at)),
      for (var i = 0; i < 3; i++)
        TextButton(
          onPressed: () {
            setState(() => _on = i);
            if (_at.hasClients) _at.jumpToPage(i);
          },
          child: Text('Go to $i'),
        ),
    ],
  );
}

class _Kept extends StatefulWidget {
  const _Kept({required this.child});

  final Widget child;

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
