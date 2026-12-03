import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/runtime.dart';

// The SDK's screens (mark, describe, result) under the conditions of real
// phones: text at 200 %, right to left, dark mode, a tablet and a rotation
// in the middle of an annotation. None may overflow (T-54).

final _bug = find.byIcon(Icons.bug_report_outlined);

Widget _app() => NabrilaScope(
  child: MaterialApp(
    navigatorObservers: [Nabrila.navigatorObserver],
    home: const Scaffold(body: Center(child: Text('Home'))),
  ),
);

Future<void> _until(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    // By time, not by count: a slow runner takes longer on each pump.
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 30) && !done()) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });
  await tester.pump();
}

Future<NabrilaRuntime> _start(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  Locale? locale,
  Brightness? brightness,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  if (locale != null) {
    tester.platformDispatcher.localeTestValue = locale;
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
  }
  if (brightness != null) {
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  }
  final dir = Directory.systemTemp.createTempSync('nabrila-screens-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final runtime = NabrilaRuntime(
    appKey: 'nbr_test',
    storageDir: () async => dir,
  );
  Nabrila.debugSetRuntime(runtime);
  addTearDown(() => Nabrila.debugSetRuntime(null));
  addTearDown(runtime.delivery.dispose);
  await tester.pumpWidget(_app());
  await tester.runAsync(() async => tester.tap(_bug));
  await _until(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
  return runtime;
}

/// Walks the three screens and checks that none overflowed.
Future<void> _walk(WidgetTester tester, {bool result = true}) async {
  expect(find.byType(RawImage), findsOneWidget);
  // Mark: a line, a point and a hidden block.
  final picture = tester.getRect(find.byType(RawImage));
  await tester.dragFrom(picture.center, const Offset(60, 40));
  await tester.pump();
  await tester.tap(find.byIcon(Icons.my_location));
  await tester.pump();
  await tester.tapAt(picture.center);
  await tester.pump();
  expect(tester.takeException(), isNull, reason: 'mark');

  // Describe: every kind picked, the longest texts on screen.
  await tester.tap(find.byType(FilledButton));
  await tester.pump();
  await tester.tap(find.byType(ChoiceChip).at(2));
  await tester.pump();
  await tester.scrollUntilVisible(
    find.byIcon(Icons.lock_outline),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: 'describe');

  if (!result) return _settle(tester);
  // Result: sending against a server that is down ends in the failed view.
  await tester.runAsync(() async => tester.tap(find.text('Send')));
  await _until(
    tester,
    () => find.textContaining('saved on this phone').evaluate().isNotEmpty,
  );
  await tester.pump();
  expect(tester.takeException(), isNull, reason: 'result');
  await _settle(tester);
}

/// Lets the requests still on their way (the config) finish, so no timer is
/// left pending when the test ends.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  testWidgets('text at 200 %: no overflow in any screen', (tester) async {
    await _start(tester, textScale: 2);
    await _walk(tester);
  });

  testWidgets('text at 200 % on a small phone: no overflow', (tester) async {
    await _start(tester, size: const Size(320, 568), textScale: 2);
    await _walk(tester);
  });

  testWidgets('right to left: the flow follows the direction', (tester) async {
    await _start(tester, locale: const Locale('ar'));
    expect(
      Directionality.of(tester.element(find.byType(RawImage))),
      TextDirection.rtl,
    );
    await _walk(tester);
  });

  testWidgets('right to left with text at 200 %', (tester) async {
    await _start(tester, locale: const Locale('he'), textScale: 2);
    await _walk(tester);
  });

  testWidgets('dark mode: no overflow', (tester) async {
    await _start(tester, brightness: Brightness.dark);
    await _walk(tester, result: false);
  });

  testWidgets('a tablet: no overflow', (tester) async {
    await _start(tester, size: const Size(1024, 1366));
    await _walk(tester, result: false);
  });

  testWidgets('a tablet in landscape with text at 200 %', (tester) async {
    await _start(tester, size: const Size(1366, 1024), textScale: 2);
    await _walk(tester, result: false);
  });

  testWidgets('a rotation in the middle of an annotation keeps the drawings', (
    tester,
  ) async {
    await _start(tester);
    final picture = tester.getRect(find.byType(RawImage));
    await tester.dragFrom(picture.center, const Offset(60, 40));
    await tester.pump();
    final undo = find.widgetWithIcon(IconButton, Icons.undo);
    expect(tester.widget<IconButton>(undo).onPressed, isNotNull);

    // A finger is still down when the phone turns.
    final finger = await tester.startGesture(picture.center);
    await finger.moveBy(const Offset(20, 20));
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    await finger.moveBy(const Offset(20, 0));
    await finger.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    // The first line is still there: undo removes it, and then a second one.
    expect(tester.widget<IconButton>(undo).onPressed, isNotNull);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.widget<IconButton>(undo).onPressed, isNotNull);
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _settle(tester);
  });
}
