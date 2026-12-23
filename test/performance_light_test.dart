import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/flow_tokens.g.dart';
import 'package:nabrila/src/performance/light_switch.dart';
import 'package:nabrila/src/performance/live_reading.dart';
import 'package:nabrila/src/performance/performance_card.dart';
import 'package:nabrila/src/performance/performance_light.dart';
import 'package:nabrila/src/performance/performance_rules.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/metered_app.dart';

final _light = find.byType(PerformanceLight);
final _edge = find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).border?.top.width == 6,
);

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('nabrila-light'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<MeteredApp> start(WidgetTester tester, {bool on = true}) async {
    final app = MeteredApp(tester);
    final runtime =
        NabrilaRuntime(
            appKey: 'nbr_test',
            clock: () =>
                DateTime.fromMicrosecondsSinceEpoch(app.now + 900000000),
            storageDir: () async => dir,
          )
          ..performance = app.meter
          ..light.value = on;
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      const NabrilaScope(
        child: MaterialApp(home: Scaffold(body: Text('app'))),
      ),
    );
    await app.rest(const Duration(seconds: 2));
    return app;
  }

  testWidgets('says how the app runs, in a color and a word', (tester) async {
    final app = await start(tester);
    // Late pictures, none of them long enough to be a freeze.
    Future<void> late(int pictures) async {
      for (var i = 0; i < pictures; i++) {
        app
          ..moving(1, build: 62)
          ..moving(20);
      }
      await app.rest(const Duration(seconds: 1));
    }

    app.moving(40);
    await app.rest(const Duration(seconds: 1));
    // One alone goes unnoticed.
    await late(1);
    // Well, it only shows a tick; a screen reader still says it.
    expect(
      find.descendant(of: _light, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Performance right now: Runs well'),
      findsOneWidget,
    );
    await late(2);
    expect(find.text('A bit slow'), findsOneWidget);
    await late(5);
    expect(find.text('Slow'), findsOneWidget);
  });

  testWidgets('a freeze lights the edge for a moment and is told for three '
      'seconds', (tester) async {
    final app = await start(tester);
    app
      ..moving(40)
      ..moving(1, build: 320);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    final told = find.textContaining(RegExp(r'^Froze for 3\d\d ms$'));
    expect(told, findsOneWidget);
    expect(_edge, findsOneWidget);
    await app.rest(const Duration(milliseconds: 900));
    expect(_edge, findsNothing);
    expect(told, findsOneWidget);
    await app.rest(const Duration(seconds: 3));
    expect(told, findsNothing);
  });

  testWidgets('its own pictures never call it back', (tester) async {
    final app = await start(tester);
    app.moving(60);
    await app.rest(const Duration(seconds: 1));
    var called = 0;
    app.meter.changes.addListener(() => called++);
    app.meter.willDraw();
    tester.binding.scheduleFrame();
    await app.picture();
    expect(called, 0);
    await app.rest(const Duration(seconds: 5));
    expect(called, 0);
  });

  testWidgets('a tap opens the numbers, and Hide is remembered', (
    tester,
  ) async {
    final app = await start(tester);
    app
      ..moving(60)
      ..meter.request(const Duration(milliseconds: 1840));
    await app.rest(const Duration(seconds: 2));
    await tester.tap(find.text('A bit slow'));
    await tester.pump();
    expect(find.text('Performance right now'), findsOneWidget);
    expect(find.text('100% smooth'), findsOneWidget);
    expect(find.text('1.8 s'), findsOneWidget);
    expect(find.textContaining('debug build'), findsOneWidget);
    // The card is not the app's: a tap on it is no tap of the app.
    expect(NabrilaRuntime.current!.buffer.toJson(), isEmpty);
    await tester.runAsync(() async {
      await tester.tap(find.text('Hide'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(_light, findsNothing);
    final next = LightSwitch(true, storageDir: () async => dir);
    await tester.runAsync(next.restore);
    expect(next.value, isFalse);
    await app.rest(const Duration(seconds: 1));
  });

  testWidgets('is outside of what a report captures', (tester) async {
    await start(tester);
    final captured = find
        .ancestor(of: find.text('app'), matching: find.byType(RepaintBoundary))
        .last;
    expect(find.descendant(of: captured, matching: _light), findsNothing);
  });

  testWidgets('moves with the finger and stays inside the window', (
    tester,
  ) async {
    await start(tester);
    final pill = find.text('Measuring');
    final from = tester.getCenter(pill);
    await tester.drag(pill, const Offset(60, 200));
    await tester.pump();
    final by = tester.getCenter(pill) - from;
    expect(by.dx, inInclusiveRange(20, 60));
    expect(by.dy, inInclusiveRange(150, 200));
    await tester.drag(pill, const Offset(4000, 4000));
    await tester.pump();
    final window = Offset.zero & const Size(800, 600);
    expect(window.contains(tester.getCenter(pill)), isTrue);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('it is off until somebody asks for it', (tester) async {
    await start(tester, on: false);
    expect(_light, findsNothing);
  });

  for (final (locale, percent, time) in [
    ('es', r'^9\d,\d % fluido$', '1,2 s'),
    ('pt', r'^9\d,\d% fluido$', '1,2 s'),
    ('en', r'^9\d\.\d% smooth$', '1.2 s'),
  ]) {
    testWidgets('the card fits a small phone with huge text ($locale)', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      tester.platformDispatcher
        ..localeTestValue = Locale(locale)
        ..textScaleFactorTestValue = 2.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final app = await start(tester);
      app
        ..moving(60)
        ..moving(1, build: 62)
        ..meter.request(const Duration(milliseconds: 1210));
      await app.rest(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: _light, matching: find.byType(LevelDot)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(PerformanceCard), findsOneWidget);
      expect(find.textContaining(RegExp(percent)), findsOneWidget);
      expect(find.text(time), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('a person turns it on from the report', (tester) async {
    await start(tester, on: false);
    final ValueListenable<bool> light = NabrilaRuntime.current!.light;
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.bug_report_outlined));
      for (var i = 0; i < 100; i++) {
        await tester.pump();
        if (find.text('Next').evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    final choice = find.text('Show performance live');
    await tester.scrollUntilVisible(
      choice,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.runAsync(() async {
      await tester.tap(choice);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    expect(light.value, isTrue);
    await tester.pumpAndSettle();
  });

  group('the reading', () {
    test('takes the worst of what was measured', () {
      expect(const LiveReading().level, isNull);
      expect(const LiveReading(tapMs: 60).level, Level.good);
      expect(const LiveReading(tapMs: 60, requestMs: 2000).level, Level.fair);
      expect(
        const LiveReading(tapMs: 60, requestMs: 2000, stallMs: 300).level,
        Level.poor,
      );
    });

    test('each level has its own color', () {
      expect(
        {for (final level in Level.values) levelColor(level)},
        {FlowTokens.levelGood, FlowTokens.levelFair, FlowTokens.levelPoor},
      );
    });
  });
}
