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
}
