import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/runtime.dart';

// A screen that the phone's own back button closes leaves no touch behind: the
// report says who closed it.

Future<NabrilaRuntime> _open(WidgetTester tester) async {
  final runtime = NabrilaRuntime(appKey: 'nbr_test');
  Nabrila.debugSetRuntime(runtime);
  addTearDown(() => Nabrila.debugSetRuntime(null));
  addTearDown(runtime.delivery.dispose);
  await tester.pumpWidget(
    NabrilaScope(
      child: MaterialApp(
        navigatorObservers: [Nabrila.navigatorObserver],
        home: const Text('Home'),
        routes: {'/pin': (_) => const Text('PIN')},
      ),
    ),
  );
  await _toPin(tester);
  return runtime;
}

Future<void> _toPin(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('/pin');
  await tester.pumpAndSettle();
}

Future<void> _gesture(WidgetTester tester, String method, [Object? args]) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );

void main() {
  testWidgets('the back button is told apart from a pop of the app', (
    tester,
  ) async {
    final runtime = await _open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(runtime.buffer.last?.fields, containsPair('action', 'pop'));
    expect(runtime.buffer.last?.fields, containsPair('system', true));

    await _toPin(tester);
    expect(runtime.buffer.last?.fields, isNot(contains('system')));
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(runtime.buffer.last?.fields, containsPair('action', 'pop'));
    expect(runtime.buffer.last?.fields, isNot(contains('system')));
  });

  testWidgets('and so is the back gesture', (tester) async {
    final runtime = await _open(tester);
    await _gesture(tester, 'startBackGesture', {
      'touchOffset': [5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await tester.pump(const Duration(milliseconds: 100));
    await _gesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(runtime.buffer.last?.fields, containsPair('system', true));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('a touch after a gesture that was given up takes the credit', () {
    final runtime = NabrilaRuntime(appKey: 'nbr_test')..backStarted();
    runtime
      ..recordTap(xNorm: .1, yNorm: .1, targetHint: 'Close')
      ..recordNavigation(action: 'pop', fromRoute: '/pin', toRoute: '/');
    expect(runtime.buffer.last?.fields, isNot(contains('system')));
  });
}
