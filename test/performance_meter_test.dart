import 'dart:async';

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/src/performance/phone_use.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/runtime.dart';
import 'package:nabrila/nabrila.dart';

import 'support/metered_app.dart';

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  /// An app with a list and two buttons, one of them with nothing to do.
  Future<MeteredApp> start(WidgetTester tester, {VoidCallback? onWork}) async {
    final app = MeteredApp(tester);
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      clock: () => DateTime.fromMicrosecondsSinceEpoch(app.now + 900000000),
      storageDir: () async => null,
    )..performance = app.meter;
    Nabrila.debugSetRuntime(runtime);
    var count = 0;
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      onWork?.call();
                      count++;
                    }),
                    child: Text('Count $count'),
                  ),
                  GestureDetector(
                    onTap: () => onWork?.call(),
                    child: const Text('Nothing'),
                  ),
                  Expanded(
                    child: ListView(
                      children: [
                        for (var i = 0; i < 60; i++)
                          SizedBox(height: 60, child: Text('Row $i')),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    app.tell(vsync: app.now);
    await app.rest(const Duration(seconds: 2));
    return app;
  }

  testWidgets('a tap counts until the picture that answers it', (tester) async {
    final app = await start(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.textContaining('Count')),
    );
    await tester.pump();
    app.now += 40000;
    final up = app.now;
    await gesture.up(timeStamp: Duration(microseconds: up - 6000));
    await app.picture(build: 70, raster: 8);
    expect(app.report['taps'], [
      (up - 6000 - 5000000) ~/ 1000,
      (6000 + 78000) ~/ 1000,
    ]);
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a page nobody announced opens when the app began to paint it', (
    tester,
  ) async {
    final app = await start(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/error'),
          // The app's thread builds it for 300 ms, and only then does the SDK
          // find it.
          builder: (_) {
            if (app.meter.log.current?.route != '/error') app.now += 300000;
            return const Text('It failed');
          },
        ),
      ),
    );
    final vsync = app.now;
    await tester.pump();
    expect(app.now, vsync + 300000);
    app.now += 8000;
    app.tell(vsync: vsync, build: 300, raster: 8);
    final [home, error] = app.list('screens');
    expect(error['route'], '/error');
    expect(error['openMs'], closeTo(317, 20));
    expect(error['tMs'], (vsync - 5000000) ~/ 1000);
    expect((home['tMs']! as int) + (home['ms']! as int), error['tMs']);
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a page a tap opens, or closes, is not shown by the picture of '
      'the button', (tester) async {
    final app = await start(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    /// Presses the button, which paints its answer to the finger, and lets
    /// [then] change the screen as it goes up. The SDK looks for the screen
    /// between that picture and the first of the next screen.
    Future<Map<String, Object?>> press(void Function() then) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.textContaining('Count')),
      );
      final pressed = app.now;
      await tester.pump(const Duration(milliseconds: 100));
      final button = app.number;
      app.now += 20000;
      await gesture.up(timeStamp: Duration(microseconds: app.now));
      final up = app.now;
      then();
      await tester.idle();
      app.tell(vsync: pressed, frame: button);
      app.now += 2000;
      await app.picture(build: 180, raster: 8);
      expect(app.number, greaterThan(button));
      final screen = app.list('screens').last;
      expect(screen['openMs'], closeTo((app.now - up) / 1000, 20));
      await tester.pumpAndSettle();
      app.tell(vsync: app.now);
      await app.rest(const Duration(seconds: 2));
      return screen;
    }

    final page = MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/page'),
      builder: (_) => TextButton(onPressed: () {}, child: const Text('Count')),
    );
    final opened = await press(() => unawaited(navigator.push(page)));
    expect(opened['route'], '/page');
    final back = await press(navigator.pop);
    expect(back['route'], '/');
  });

  testWidgets('a page announced half way through a picture is not shown by '
      'the one before', (tester) async {
    final app = await start(tester);
    // The last picture is still on its way to the screen.
    final before = app.now;
    await app.picture(raster: 0);
    app.number++;
    app.meter.screen('/error');
    app.tell(vsync: before, frame: app.number - 1);
    expect(app.list('screens').last['route'], '/');
    app.now += 20000;
    app.tell(vsync: app.now - 15000);
    final [_, error] = app.list('screens');
    expect(error['openMs'], greaterThan(0));
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a tap that draws nothing waits for nothing', (tester) async {
    final app = await start(tester);
    await tester.tap(find.text('Nothing'));
    await app.rest(const Duration(seconds: 3));
    await tester.tap(find.textContaining('Count'));
    await app.picture();
    final taps = (app.report['taps']! as List).cast<int>();
    expect(taps, hasLength(2));
    expect(taps.last, lessThan(20));
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a drag is not a tap', (tester) async {
    final app = await start(tester);
    await tester.drag(find.byType(ListView), const Offset(0, -kTouchSlop * 6));
    await app.picture();
    expect(app.report['taps'], isNull);
    await app.rest(const Duration(seconds: 3));
  });

  testWidgets('pictures while a list moves count as scroll', (tester) async {
    final app = await start(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    for (var i = 0; i < 40; i++) {
      await gesture.moveBy(const Offset(0, -12));
      await app.picture(build: i == 20 ? 140 : 4);
      app.now += 8000;
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final scroll = app.list('screens').last['scroll']! as Map;
    expect(scroll['movingMs'], greaterThan(300));
    expect(scroll['worstMs'], greaterThan(90));
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a list that lags behind the finger loses time', (tester) async {
    for (final (build, lost) in [(4, 0), (45, 0.6)]) {
      final app = await start(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(const Offset(0, -12));
        // The next touch waits until the app's thread is free.
        await app.picture(build: build);
        app.now += build == 4 ? 7667 : 0;
      }
      await gesture.up();
      final scroll = app.list('screens').last['scroll']! as Map;
      final share =
          ((scroll['lostMs'] ?? 0) as int) / (scroll['movingMs'] as int);
      expect(share, closeTo(lost, 0.1), reason: '$build ms each');
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await app.rest(const Duration(seconds: 2));
    }
  });

  testWidgets('a list that never says it ended is not one that moves', (
    tester,
  ) async {
    final app = await start(tester);
    // The page closes half way through a scroll.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -12));
      await app.picture();
      app.now += 8000;
    }
    expect(app.list('screens').last['scroll'], isNotNull);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .pushAndRemoveUntil(
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => const Center(child: _Turning()),
            transitionDuration: Duration.zero,
          ),
          (_) => false,
        );
    await app.picture();
    expect(find.byType(ListView), findsNothing);
    await gesture.up();
    for (var i = 0; i < 60; i++) {
      await app.picture(pump: const Duration(milliseconds: 16));
      app.now += 8000;
    }
    final screen = app.list('screens').last;
    expect(screen['movingMs'], greaterThan(800));
    expect(screen['scroll'], isNull);
    await tester.pumpWidget(const SizedBox());
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a freeze after a tap is seen with nothing to draw', (
    tester,
  ) async {
    late MeteredApp app;
    app = await start(tester, onWork: () => app.now += 420000);
    await tester.tap(find.text('Nothing'));
    await tester.pump(const Duration(milliseconds: 1));
    final stall = app.list('stalls').single;
    expect(stall['in'], 'busy');
    expect(stall['ms'], 420);
    await app.rest(const Duration(seconds: 2));
  });

  testWidgets('a request counts from when it goes out', (tester) async {
    final app = await start(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/orders'),
          builder: (_) => const Text('Loading'),
        ),
      ),
    );
    await app.picture();
    final request = app.meter.callStarts();
    await app.rest(const Duration(milliseconds: 1500));
    expect(app.list('screens').last['route'], '/orders');
    expect(app.list('screens').last['readyMs'], isNull);
    // The light tells how long it has been, before the answer comes.
    expect(app.meter.read().requestMs, closeTo(1500, 60));
    app.meter.callEnds(request);
    app.moving(3);
    await app.rest(const Duration(seconds: 2));
    expect(app.list('screens').last['readyMs'], closeTo(1550, 100));
  });

  testWidgets('an answer that comes with the app away freezes nothing', (
    tester,
  ) async {
    final app = await start(tester);
    void go(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    go(AppLifecycleState.inactive);
    go(AppLifecycleState.hidden);
    go(AppLifecycleState.paused);
    app.meter.request(const Duration(milliseconds: 300));
    // The phone puts the app to sleep, and nothing of it runs meanwhile.
    app.now += 600000000;
    await tester.pump(const Duration(seconds: 1));
    go(AppLifecycleState.hidden);
    go(AppLifecycleState.inactive);
    go(AppLifecycleState.resumed);
    await app.rest(const Duration(seconds: 2));
    expect(app.report['stalls'], isNull);
  });

  testWidgets('it goes on when the app comes back under another key', (
    tester,
  ) async {
    final app = MeteredApp(tester);
    Nabrila.debugSetRuntime(
      NabrilaRuntime(appKey: 'nbr_test', storageDir: () async => null)
        ..performance = app.meter,
    );
    Widget scope(String key) => NabrilaScope(
      key: ValueKey(key),
      child: MaterialApp(home: Scaffold(body: Text(key))),
    );
    await tester.pumpWidget(scope('one'));
    await tester.pumpWidget(scope('two'));
    await app.rest(const Duration(seconds: 2));
    app.moving(5);
    final frames = app.list('screens').last['frames']! as int;
    app.moving(5);
    expect(app.list('screens').last['frames'], frames + 5);
    await tester.pumpWidget(const SizedBox());
    app.moving(5);
    expect(app.list('screens').last['frames'], frames + 5, reason: 'let go');
  });

  testWidgets('at rest there is no work', (tester) async {
    final app = await start(tester);
    await tester.tap(find.textContaining('Count'));
    await app.rest(const Duration(seconds: 3));
    final frames = app.number;
    await tester.pump(const Duration(minutes: 5));
    // A timer left would fail the test when it ends.
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    expect(app.number, frames);
  });

  testWidgets('a paused meter keeps what it had and adds nothing', (
    tester,
  ) async {
    final app = await start(tester);
    final before = app.list('screens').last['frames'];
    app.meter.pause();
    app.moving(20, build: 200);
    expect(app.list('screens').last['frames'], before);
    expect(app.report['stalls'], isNull);
    app.meter.resume();
    app.moving(5);
    expect(app.list('screens').last['frames'], (before! as int) + 5);
  });

  testWidgets('the phone is asked now and then, and the start is told', (
    tester,
  ) async {
    final app = MeteredApp(tester)
      ..signals = const Signals(thermal: 2, powerSave: true)
      ..use = const PhoneUse(
        cpuMicros: 700000,
        memoryBytes: 180 * 1024 * 1024,
        ageMicros: 1800000,
      );
    app.meter.attach();
    addTearDown(app.meter.detach);
    await tester.pumpWidget(const SizedBox());
    app.now += 200000;
    app.tell(vsync: app.now - 9000);
    await tester.pump();
    // The process is 1.8 s old when asked, and the picture came 0.2 s later.
    expect(app.report['startMs'], closeTo(2000, 34));
    final phone = app.list('phone').single;
    expect(phone['memoryMb'], 180);
    expect(phone['heat'], 2);
    expect(phone['powerSave'], isTrue);
    await app.meter.samplePhone();
    expect(app.list('phone'), hasLength(1), reason: 'asked a moment ago');
    app.now += 6000000;
    app.use = const PhoneUse(cpuMicros: 3700000, memoryBytes: 1);
    await app.meter.samplePhone();
    expect(app.list('phone').last['cpu'], closeTo(3000000 / 62000, 1));
    // The replay asks a moment later: its answer takes the place of this one.
    app.now += 4000;
    app.use = const PhoneUse(cpuMicros: 3900000, memoryBytes: 1);
    await app.meter.phoneSays(const Signals(lowMemory: true));
    expect(app.list('phone'), hasLength(2));
    expect(app.list('phone').last['cpu'], closeTo(3200000 / 62000, 1));
    expect(app.list('phone').last['lowMemory'], isTrue);
  });

  testWidgets('what the first picture takes is the start and not a freeze', (
    tester,
  ) async {
    final app = MeteredApp(tester)..use = const PhoneUse(ageMicros: 900000);
    app.meter.attach();
    addTearDown(app.meter.detach);
    await tester.pumpWidget(const SizedBox());
    final vsync = app.now;
    app.now += 400000;
    app.tell(vsync: vsync, build: 390, raster: 10);
    await tester.pump();
    expect(app.report['startMs'], closeTo(1300, 34));
    expect(app.report['stalls'], isNull);
    expect(app.list('screens').single['lostMs'], isNull);
    app.now += 500000;
    app.number++;
    app.tell(vsync: app.now - 200000, build: 190, raster: 10);
    expect(app.list('stalls'), hasLength(1), reason: 'the second one does');
  });

  testWidgets('a process the system woke up long before tells no start', (
    tester,
  ) async {
    final app = MeteredApp(tester)..use = const PhoneUse(ageMicros: 3600000000);
    app.meter.attach();
    addTearDown(app.meter.detach);
    await tester.pumpWidget(const SizedBox());
    app.tell(vsync: app.now);
    await tester.pump();
    expect(app.report['startMs'], isNull);
  });

  testWidgets('an app that ran long before it was shown tells no start', (
    tester,
  ) async {
    final app = MeteredApp(tester)..use = const PhoneUse(ageMicros: 200000);
    app.meter.attach();
    addTearDown(app.meter.detach);
    await tester.pumpWidget(const SizedBox());
    // A notification: Dart ran, and the person opened the app much later.
    app.now += 2700000000;
    app.tell(vsync: app.now);
    await tester.pump();
    expect(app.report['startMs'], isNull);
  });
}

/// Something that never stops moving, with no list around.
class _Turning extends StatefulWidget {
  const _Turning();

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _turn,
    child: const SizedBox.square(dimension: 20),
  );
}
