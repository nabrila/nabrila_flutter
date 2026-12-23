// ignore_for_file: implementation_imports
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/src/design_widgets.dart';
import 'package:nabrila/src/mask.dart';
import 'package:nabrila/src/tap_resolver.dart';

// The scan of a tap does not walk the whole tree, but it must answer exactly
// what walking all of it answers. [_referenceScan] is that walk, as it was
// before it was made faster: every position of several screens is checked
// against it, from several roots.

TapScan _referenceScan(Element root, List<RenderObject> hitPath) {
  final wanted = hitPath.toSet();
  final found = <RenderObject, Element>{};
  var masked = false;
  var textField = false;
  String? label;

  void visit(Element element, bool inMask, String? field) {
    final widget = element.widget;
    final mask = inMask || widget is NabrilaMask;
    final inField =
        field ?? (isTextField(widget) ? fieldLabel(widget) ?? '' : null);
    final object = element.renderObject;
    if (element is RenderObjectElement && wanted.contains(object)) {
      found.putIfAbsent(object!, () => element);
      if (mask) masked = true;
      if (inField != null) {
        textField = true;
        if (inField.isNotEmpty) label ??= inField;
      }
    }
    element.visitChildElements((child) => visit(child, mask, inField));
  }

  visit(root, false, null);
  return (found: found, masked: masked, textField: textField, label: label);
}

const _gridStep = 14.0;

class _Screen {
  _Screen(this.name, this.build, [this.after]);

  final String name;
  final Widget Function() build;
  final Future<void> Function(WidgetTester tester)? after;
}

class _Seen {
  int positions = 0;
  int masked = 0;
  int fields = 0;
  int hinted = 0;
  int silent = 0;
}

final _boundary = GlobalKey();

Widget _app(Widget body) => Listener(
  child: RepaintBoundary(
    key: _boundary,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Title'),
          actions: [
            IconButton(
              onPressed: () {},
              icon: const Icon(Icons.search),
              tooltip: 'Search',
            ),
          ],
        ),
        body: body,
      ),
    ),
  ),
);

Widget _menu(MenuController controller, {String label = 'Menu'}) => MenuAnchor(
  controller: controller,
  menuChildren: [
    MenuItemButton(onPressed: () {}, child: const Text('Open file')),
    MenuItemButton(onPressed: () {}, child: const Text('Save file')),
  ],
  builder: (context, c, child) =>
      TextButton(onPressed: c.open, child: Text(label)),
);

List<_Screen> _screens() {
  final menuOutside = MenuController();
  final menuMasked = MenuController();
  final tooltip = GlobalKey<TooltipState>();
  final portal = OverlayPortalController();
  return [
    _Screen(
      'menu open on plain ground',
      () => _app(
        Column(
          children: [
            _menu(menuOutside),
            const Card(child: Text('Below the menu')),
          ],
        ),
      ),
      (tester) async {
        menuOutside.open();
        await tester.pump();
      },
    ),
    _Screen(
      'menu open, inside a mask',
      () => _app(
        Column(
          children: [
            NabrilaMask(child: _menu(menuMasked, label: 'Secret menu')),
            const Card(child: Text('Plain card')),
          ],
        ),
      ),
      (tester) async {
        menuMasked.open();
        await tester.pump();
      },
    ),
    _Screen(
      'overlay portal child under a mask',
      () => _app(
        Column(
          children: [
            NabrilaMask(
              child: OverlayPortal(
                controller: portal,
                overlayChildBuilder: (context) => const Positioned(
                  left: 20,
                  top: 300,
                  width: 200,
                  height: 100,
                  child: Material(child: Center(child: Text('Secret 1234'))),
                ),
                child: const Text('Anchor'),
              ),
            ),
            const Card(child: Text('Plain card')),
          ],
        ),
      ),
      (tester) async {
        portal.show();
        await tester.pump();
      },
    ),
    _Screen(
      'visible tooltip',
      () => _app(
        Center(
          child: Tooltip(
            key: tooltip,
            message: 'Delete it',
            child: IconButton(onPressed: () {}, icon: const Icon(Icons.delete)),
          ),
        ),
      ),
      (tester) async {
        tooltip.currentState!.ensureTooltipVisible();
        await tester.pump(const Duration(milliseconds: 300));
      },
    ),
    _Screen(
      'masks next to plain cards',
      () => _app(
        Column(
          children: [
            const NabrilaMask(child: Card(child: Text('4242 4242'))),
            const NabrilaMask.solid(child: Card(child: Text('PIN 1234'))),
            Card(
              child: ListTile(
                title: const Text('Plain'),
                trailing: NabrilaMask(
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.lock),
                  ),
                ),
                onTap: () {},
              ),
            ),
          ],
        ),
      ),
    ),
    _Screen(
      'text fields with and without words',
      () => _app(
        ListView(
          children: [
            const TextField(decoration: InputDecoration(labelText: 'Email')),
            const TextField(),
            const TextField(decoration: InputDecoration(hintText: 'Search')),
            const TextField(decoration: InputDecoration(labelText: '   ')),
            const NabrilaMask(
              child: TextField(decoration: InputDecoration(labelText: 'PIN')),
            ),
            Card(
              child: Column(
                children: [
                  const Text('Above'),
                  const TextField(
                    decoration: InputDecoration(labelText: 'Inner'),
                  ),
                  ElevatedButton(onPressed: () {}, child: const Text('Go')),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    _Screen(
      'translucent layer over a list',
      () => _app(
        Stack(
          children: [
            ListView(
              children: [
                for (var i = 0; i < 8; i++)
                  ListTile(title: Text('Row $i'), onTap: () {}),
              ],
            ),
            Positioned(
              left: 0,
              top: 60,
              width: 240,
              height: 120,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {},
              ),
            ),
            Positioned(
              left: 100,
              top: 200,
              width: 200,
              height: 100,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                child: const NabrilaMask(child: Text('Hidden words')),
              ),
            ),
          ],
        ),
      ),
    ),
    _Screen(
      'long list with a mask in it',
      () => _app(
        ListView.builder(
          itemCount: 200,
          itemBuilder: (context, i) => i == 3
              ? const NabrilaMask(child: ListTile(title: Text('Card 4111')))
              : ListTile(
                  title: Text('Item $i'),
                  trailing: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.edit),
                  ),
                  onTap: () {},
                ),
        ),
      ),
    ),
    _Screen(
      'dialog with a barrier and a field',
      () => _app(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('Sure?'),
                  content: const TextField(
                    decoration: InputDecoration(labelText: 'Code'),
                  ),
                  actions: [
                    TextButton(onPressed: () {}, child: const Text('OK')),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
      (tester) async {
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
      },
    ),
  ];
}

void main() {
  for (final screen in _screens()) {
    testWidgets('same answer as walking everything: ${screen.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(screen.build());
      await screen.after?.call(tester);

      final roots = <String, Element Function()>{
        'boundary': () => _boundary.currentContext! as Element,
        'scaffold': () => tester.element(find.byType(Scaffold).first),
        'navigator': () => tester.element(find.byType(Navigator).first),
        'app bar (a branch beside the body)': () =>
            tester.element(find.byType(AppBar).first),
      };
      final seen = _Seen();
      final problems = <String>[];
      final viewId = tester.view.viewId;
      for (var y = 2.0; y < 640; y += _gridStep) {
        for (var x = 2.0; x < 420; x += _gridStep) {
          final path = hitRenderObjects(viewId, Offset(x, y));
          if (path.isEmpty) continue;
          for (final entry in roots.entries) {
            final root = entry.value();
            final where = '${screen.name} / ${entry.key} @ ($x, $y)';
            final expected = _referenceScan(root, path);
            final actual = scanTap(root, path);
            if (actual.found.length != expected.found.length ||
                [
                  for (final e in expected.found.entries)
                    if (!identical(actual.found[e.key], e.value)) e.key,
                ].isNotEmpty) {
              problems.add(
                '$where: found ${actual.found.length} elements, '
                'expected ${expected.found.length}',
              );
            }
            if (actual.masked != expected.masked ||
                actual.textField != expected.textField ||
                actual.label != expected.label) {
              problems.add('$where: scan $actual != $expected');
            }
            for (final typeFallback in [true, false]) {
              final want = describeTap(
                expected,
                path,
                typeFallback: typeFallback,
              );
              final got = resolveTap(root, path, typeFallback: typeFallback);
              if (got != want) problems.add('$where: $got != $want');
              if (entry.key == 'boundary' && typeFallback) {
                seen.positions++;
                if (got.masked) seen.masked++;
                if (!got.masked && got.hint != null) seen.hinted++;
                if (expected.textField) seen.fields++;
                if (!got.masked && got.hint == null) seen.silent++;
                // Inside a mask there is never a hint.
                if (got.masked && got.hint != null) {
                  problems.add('$where: a masked tap kept its hint');
                }
              }
            }
          }
        }
      }
      expect(problems, isEmpty);
      expect(seen.positions, greaterThan(100));
      expect(seen.hinted, greaterThan(0), reason: 'some taps are named');
      if (screen.name.contains('mask')) {
        expect(seen.masked, greaterThan(0), reason: 'some taps are masked');
      }
      if (screen.name.contains('field')) {
        expect(seen.fields, greaterThan(0), reason: 'some taps are in fields');
      }
    });
  }

  testWidgets('a menu item under a mask is never named', (tester) async {
    final controller = MenuController();
    await tester.pumpWidget(
      _app(NabrilaMask(child: _menu(controller, label: 'Secret menu'))),
    );
    controller.open();
    await tester.pump();
    final root = _boundary.currentContext! as Element;
    final item = tester.getCenter(find.text('Open file'));
    final target = resolveTap(root, hitRenderObjects(tester.view.viewId, item));
    expect(target, (hint: null, masked: true, field: false));
  });

  testWidgets('a portal child under a mask is never named', (tester) async {
    final controller = OverlayPortalController()..show();
    await tester.pumpWidget(
      _app(
        NabrilaMask(
          child: OverlayPortal(
            controller: controller,
            overlayChildBuilder: (context) => const Positioned(
              left: 20,
              top: 300,
              width: 200,
              height: 100,
              child: Material(child: Center(child: Text('Secret 1234'))),
            ),
            child: const Text('Anchor'),
          ),
        ),
      ),
    );
    await tester.pump();
    final root = _boundary.currentContext! as Element;
    final target = resolveTap(
      root,
      hitRenderObjects(tester.view.viewId, const Offset(100, 350)),
    );
    expect(target, (hint: null, masked: true, field: false));
  });
}
