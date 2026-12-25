import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/runtime.dart';

// The report screen as a person uses it: the keyboard, closing, back and
// the gestures on the screenshot.

final _bug = find.byIcon(Icons.bug_report_outlined);
final _observer = Nabrila.navigatorObserver;
final _appNavigator = GlobalKey<NavigatorState>();

Widget _app(Widget home) => NabrilaScope(
  child: MaterialApp(
    navigatorKey: _appNavigator,
    navigatorObservers: [_observer],
    home: Scaffold(body: Center(child: home)),
  ),
);

Future<void> _open(
  WidgetTester tester, {
  Widget home = const Text('Home'),
}) async {
  final dir = Directory.systemTemp.createTempSync('nabrila-flow-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final runtime = NabrilaRuntime(
    appKey: 'nbr_test',
    storageDir: () async => dir,
  );
  addTearDown(runtime.delivery.dispose);
  Nabrila.debugSetRuntime(runtime);
  await tester.pumpWidget(_app(home));
  await tester.runAsync(() async {
    await tester.tap(_bug);
    for (var i = 0; i < 40 && find.text('Next').evaluate().isEmpty; i++) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });
  await tester.pump();
}

/// The route discovery rescans after a second of the real clock, which a slow
/// runner reaches: its zero timer is born in the last frame and would be
/// pending at the end of the test. A pump with a duration runs it (a bare
/// pump does not move the fake clock) and the scan restarts the stopwatch.
Future<void> _drainRouteScan(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 1));

/// A line drawn with one finger across the middle of the screenshot.
Future<void> _draw(WidgetTester tester) async {
  final picture = tester.getRect(find.byType(RawImage));
  await tester.dragFrom(picture.center, const Offset(60, 40));
  await tester.pump();
}

IconButton _undo(WidgetTester tester) =>
    tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo));

void main() {
  testWidgets('the keyboard closes with Done and with a tap outside', (
    tester,
  ) async {
    await _open(tester);
    await tester.tap(find.text('Next'));
    await tester.pump();

    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Done'));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('Done'), findsNothing);

    await tester.tap(field);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tapAt(tester.getTopLeft(field) - const Offset(0, 40));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    await _drainRouteScan(tester);
  });

  testWidgets('it opens while something private is out of its place', (
    tester,
  ) async {
    final page = SnapshotController(allowSnapshotting: true);
    addTearDown(page.dispose);
    // Never still: the old picture of a page has no masks where they are.
    await _open(
      tester,
      home: SnapshotWidget(
        controller: page,
        child: const NabrilaMask(child: Text('4021')),
      ),
    );
    expect(find.text('Next'), findsOneWidget);
    await _drainRouteScan(tester);
  });

  testWidgets('closing with nothing marked just closes', (tester) async {
    await _open(tester);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsNothing);
    expect(find.text('Discard the report?'), findsNothing);
  });

  testWidgets('closing with a drawing asks first', (tester) async {
    await _open(tester);
    await _draw(tester);

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Discard the report?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsOneWidget);
    expect(_undo(tester).onPressed, isNotNull);

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsNothing);
  });

  testWidgets('step 2 and back keep the drawing; the thumbnail goes back', (
    tester,
  ) async {
    await _open(tester);
    await _draw(tester);
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == 'Edit the marks',
      ),
    );
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(_undo(tester).onPressed, isNotNull);
  });

  testWidgets('a second finger turns the line into a zoom, with no mark', (
    tester,
  ) async {
    await _open(tester);
    final center = tester.getCenter(find.byType(RawImage));
    final first = await tester.startGesture(center);
    await first.moveBy(const Offset(0, 30));
    await tester.pump();
    final second = await tester.startGesture(center + const Offset(80, 0));
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await first.moveBy(const Offset(-10, -10));
      await second.moveBy(const Offset(10, 10));
      await tester.pump();
    }
    await first.up();
    await second.moveBy(const Offset(30, 10));
    await tester.pump();
    await second.moveBy(const Offset(30, 10));
    await second.up();
    await tester.pump();
    expect(_undo(tester).onPressed, isNull);
  });

  testWidgets('back goes a step back and never pops the app behind', (
    tester,
  ) async {
    await _open(tester);
    _appNavigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('Behind')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing, reason: 'back to step 1');
    expect(_appNavigator.currentState!.canPop(), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsNothing, reason: 'closed, nothing marked');
    expect(_appNavigator.currentState!.canPop(), isTrue);
  });
}
