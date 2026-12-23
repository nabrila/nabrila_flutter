import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/runtime.dart';

// A tap on the dim layer behind a dialog, or on a sheet's animation, must not
// be named after the framework widgets that draw them.

Widget _app() => NabrilaScope(
  child: MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => const AlertDialog(content: Text('Sure?')),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  testWidgets('a tap on the barrier of a dialog is not named after it', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    // The dim layer, away from the dialog.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    final taps = runtime.buffer
        .toJson()
        .where((e) => e['kind'] == 'tap')
        .toList();
    expect(taps, hasLength(2));
    expect(taps[0]['targetHint'], 'Open');
    expect(taps[1]['targetHint'], isNull);
    expect(taps[1]['xNorm'], isA<double>());
  });

  // Flutter drops the taps between a push and the first frame of the new
  // screen: a phone that takes long to build it leaves room for some.
  testWidgets('a tap before a new screen shows is not named after Flutter', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          routes: {'/next': (_) => const Scaffold(body: Text('Second'))},
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).pushNamed('/next'),
                child: const Text('Next'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Next'));
    await tester.tapAt(const Offset(200, 300));
    await tester.pumpAndSettle();

    expect(find.text('Second'), findsOneWidget);
    expect(_hints(runtime), ['Next', null]);
  });

  testWidgets('a tap on a bare surface is named after the widget of the app', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      const NabrilaScope(
        child: MaterialApp(home: Scaffold(body: ProductCard())),
      ),
    );
    await tester.tap(find.byKey(const Key('surface')));
    await tester.pumpAndSettle();

    expect(_hints(runtime), ['ProductCard']);
  });

  testWidgets('a tap on a bare spot is named after the widget of the app', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          home: PlansPage(
            child: Scaffold(
              appBar: AppBar(title: const Text('Plans')),
              body: ListView(
                children: [
                  PlanBox(
                    child: AnimatedContainer(
                      duration: Duration.zero,
                      height: 100,
                      color: const Color(0xFFEEEEEE),
                    ),
                  ),
                  const Card(child: SizedBox(height: 100, width: 100)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tapAt(const Offset(400, 100));
    await tester.tapAt(const Offset(400, 210));
    await tester.tapAt(const Offset(400, 500));
    await tester.tapAt(const Offset(600, 20));
    await tester.pumpAndSettle();
    expect(_hints(runtime), ['PlanBox', 'Card', 'PlansPage', 'AppBar']);
  });

  testWidgets('a finger that drags is told as a swipe, with the way it went', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                const NabrilaMask(child: SizedBox(height: 100)),
                for (var i = 0; i < 30; i++)
                  SizedBox(
                    height: 100,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Text('Row $i'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    // A finger never stays exactly where it landed.
    await tester.tap(find.text('Row 1'));
    await tester.dragFrom(const Offset(10, 305), const Offset(3, -9));
    await tester.dragFrom(const Offset(10, 305), const Offset(200, 20));
    await tester.dragFrom(const Offset(40, 50), const Offset(0, 40));
    await tester.dragFrom(const Offset(700, 400), const Offset(0, -150));
    await tester.pumpAndSettle();

    final taps = runtime.buffer.toJson();
    expect(taps.map((tap) => tap['swipe']), [null, null, 'right', null, 'up']);
    // On a mask there is no place, and no way either.
    expect([taps[3]['xNorm'], taps[3]['targetHint']], [null, null]);
    // The empty part of a list says nothing, and no widget of the app is there.
    expect([taps[2]['targetHint'], taps[4]['targetHint']], ['Row 2', null]);
  });
}

List<Object?> _hints(NabrilaRuntime runtime) => [
  for (final event in runtime.buffer.toJson())
    if (event['kind'] == 'tap') event['targetHint'],
];

class PlansPage extends StatelessWidget {
  const PlansPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class PlanBox extends PlansPage {
  const PlanBox({super.key, required super.child});
}

class ProductCard extends StatelessWidget {
  const ProductCard({super.key});

  @override
  Widget build(BuildContext context) => const Material(
    child: ColoredBox(
      key: Key('surface'),
      color: Color(0xFF224466),
      child: SizedBox(width: 200, height: 200),
    ),
  );
}
