import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/performance/frame_judge.dart';
import 'package:nabrila/src/performance/performance_log.dart';
import 'package:nabrila/src/performance/performance_report.dart';
import 'package:nabrila/src/performance/screen_visit.dart';

import 'support/fake_engine.dart';

/// A log fed by a simulated engine.
class _App {
  final PerformanceLog log = PerformanceLog();
  final FakeEngine engine = FakeEngine(judge: FrameJudge());

  int get now => engine.now;

  void screen(String route) =>
      log.screen(route, at: now, firstFrame: engine.number);

  /// Pictures for [ms], the last one with nothing after it.
  void move(int ms, {bool scrolling = false}) {
    final until = now + ms * 1000;
    while (now < until) {
      log.frame(engine.judged(scrolling: scrolling));
    }
    log.frame(engine.judged(moving: false, scrolling: scrolling));
  }

  Map<String, Object?> report() => performanceJson(
    log,
    toReport: (micros) => micros ~/ 1000 - 1000,
    now: now,
    build: 'release',
    refreshRate: 60,
  )!;

  List<Map<String, Object?>> get screens =>
      (report()['screens']! as List).cast();
}

void main() {
  test('each screen keeps its own movement', () {
    final app = _App()
      ..screen('/home')
      ..move(400);
    app.engine.rest(1000);
    app.screen('/catalog');
    app.move(300);
    app.log.frame(app.engine.judged(build: 150, scrolling: true));
    app.move(600, scrolling: true);
    final [home, catalog] = app.screens;
    expect(home['route'], '/home');
    expect(home['lostMs'], isNull);
    expect(home['late'], isNull);
    expect(home['ms'], greaterThan(1300));
    expect(catalog['late'], 1);
    expect(catalog['lostMs'], closeTo(140, 25));
    expect(catalog['worstMs'], catalog['lostMs']);
    final scroll = catalog['scroll']! as Map;
    expect(scroll['movingMs'], closeTo(750, 60));
    expect(scroll['lostMs'], catalog['lostMs']);
    expect(scroll['lostIn'], {'build': scroll['lostMs']});
  });

  test('a freeze is told once, with what took so long', () {
    final app = _App()
      ..screen('/home')
      ..move(200);
    app.log.frame(app.engine.judged(build: 320));
    // The thread saw the same freeze.
    app.log.blocked(app.now - 310000, app.now);
    app.move(200);
    final stalls = (app.report()['stalls']! as List).cast<Map>();
    expect(stalls, hasLength(1));
    expect(stalls.single['in'], 'build');
    expect(stalls.single['ms'], closeTo(320, 25));
    expect(stalls.single['buildMs'], 320);
  });

  test('a freeze with nothing moving is told too', () {
    final app = _App()
      ..screen('/home')
      ..move(200);
    app.engine.rest(500);
    app.log.blocked(app.now, app.now + 450000);
    final stall = ((app.report()['stalls']! as List).single as Map);
    expect(stall['in'], 'busy');
    expect(stall['ms'], 450);
    expect(stall['buildMs'], isNull);
  });

  test('a short wait is not a freeze', () {
    final app = _App()
      ..screen('/home')
      ..move(200);
    app.log.blocked(app.now, app.now + 60000);
    expect(app.report()['stalls'], isNull);
  });

  test('a screen opens when its first picture shows, counted from the tap', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    app.engine.rest(500);
    app.log.tapped(app.now);
    app.engine.busy(200);
    app.engine.rest(200);
    app.screen('/product');
    app.move(300);
    app.engine.rest(500);
    final product = app.screens.last;
    expect(product['openMs'], closeTo(230, 25));
    expect(product['readyMs'], closeTo(530, 60));
  });

  test('a tap long ago did not ask for the screen', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    app.log.tapped(app.now);
    app.engine.rest(9000);
    app.screen('/product');
    app.move(100);
    expect(app.screens.last['openMs'], lessThan(60));
  });

  test('a screen is ready after what it was loading arrives', () {
    final app = _App()..screen('/catalog');
    final asked = app.now;
    app.move(300);
    // The answer comes a second later and paints the list.
    app.engine.rest(1000);
    app.log.request(Request(asked + 20000, app.now));
    app.move(100);
    app.engine.rest(800);
    // Something else, much later, that it was not waiting for.
    app.log.request(Request(app.now, app.now + 900000));
    app.engine.rest(900);
    app.move(100);
    app.engine.rest(500);
    expect(app.screens.single['readyMs'], closeTo(1420, 60));
  });

  test('a screen is not ready while something it asked for has not come', () {
    final app = _App()..screen('/orders');
    app.move(300);
    final request = Request(app.now - 280000);
    app.log.request(request);
    app.engine.rest(4000);
    // A spinner that stopped, or none at all: the list is not there.
    expect(app.screens.single['readyMs'], isNull);
    request.end = app.now;
    app.move(100);
    app.engine.rest(500);
    expect(app.screens.single['readyMs'], closeTo(4420, 60));
  });

  test('a request of another screen keeps this one waiting for nothing', () {
    final app = _App()..screen('/home');
    app.move(100);
    app.log.request(Request(app.now));
    app.engine.rest(3000);
    app.screen('/orders');
    app.move(300);
    app.engine.rest(600);
    expect(app.screens.first['readyMs'], isNull);
    expect(app.screens.last['readyMs'], closeTo(300, 60));
  });

  test('scrolling as soon as a screen opens does not make it slow', () {
    final app = _App()..screen('/catalog');
    final asked = app.now;
    app.move(300);
    app.log.touched(app.now);
    app.move(4000);
    app.engine.rest(500);
    expect(app.screens.single['readyMs'], closeTo(300, 60));

    // It was still waiting for its list: complete when the list came, and
    // not when the person stopped.
    app.screen('/orders');
    final opened = app.now;
    app.move(300);
    app.log.touched(app.now);
    app.move(1200);
    app.log.request(Request(opened + 20000, app.now));
    app.move(3000);
    app.engine.rest(500);
    expect(app.screens.last['readyMs'], closeTo(1500, 60));
    expect(opened, greaterThan(asked));
  });

  test('a screen that never stops is never ready', () {
    final app = _App()
      ..screen('/loading')
      ..move(4000);
    expect(app.screens.single['readyMs'], isNull);
  });

  test('the slowest answer to a tap is kept by screen', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    app.log
      ..answered(app.now, 48000)
      ..answered(app.now + 1000, 260000);
    expect(app.screens.single['tapMs'], 260);
    final taps = (app.report()['taps']! as List).cast<int>();
    expect(taps.first, inInclusiveRange(100, 140));
    expect(taps.skip(1), [48, 1, 260]);
  });

  test('late pictures are told in order, each from the one before', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    for (final build in [60.0, 90.0]) {
      app.log.frame(app.engine.judged(build: build));
      app.move(500);
    }
    final late = (app.report()['late']! as List).cast<int>();
    expect(late, hasLength(4));
    expect(late[0], greaterThan(90));
    // Each came after a rest: the first two refreshes are its own time.
    expect(late[1], closeTo(60 - 33, 17));
    expect(late[2], closeTo(580, 60));
    expect(late[3], closeTo(90 - 33, 17));
  });

  test('the processor is the share used since the sample before', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    app.log
      ..sample(PhoneSample(at: app.now, cpuMicros: 500000))
      ..sample(
        PhoneSample(
          at: app.now + 1000000,
          cpuMicros: 850000,
          memoryBytes: 210 * 1024 * 1024,
          heat: 2,
          powerSave: true,
        ),
      );
    final phone = (app.report()['phone']! as List).cast<Map>();
    expect(phone.first['cpu'], isNull);
    expect(phone.last, {
      'tMs': phone.first['tMs']! as int == 0 ? 1000 : phone.last['tMs'],
      'cpu': 35,
      'memoryMb': 210,
      'heat': 2,
      'powerSave': true,
    });
    expect(app.screens.single['memoryMb'], 210);
  });

  test('a picture only the SDK asked for is not movement of the app', () {
    final app = _App()
      ..screen('/home')
      ..move(100);
    final before = app.screens.single['frames'];
    app.engine.rest(400);
    app.log.frame(app.engine.judged(moving: false, ours: true));
    expect(app.screens.single['frames'], before);
  });

  test('old screens, freezes and taps make room for the new ones', () {
    final app = _App();
    for (var i = 0; i < 60; i++) {
      app
        ..screen('/s$i')
        ..move(20);
      app.log
        ..blocked(app.now, app.now + 200000)
        ..answered(app.now, 1000);
      app.engine.rest(1000);
    }
    final report = app.report();
    expect(report['screens'], hasLength(30));
    expect((report['screens']! as List).last, containsPair('route', '/s59'));
    expect(report['stalls'], hasLength(40));
    expect(report['taps'], hasLength(120));
  });

  test('nothing measured, nothing sent', () {
    expect(
      performanceJson(
        PerformanceLog(),
        toReport: (micros) => micros,
        now: 0,
        build: 'debug',
        refreshRate: 60,
      ),
      isNull,
    );
  });

  test('a cleared session forgets its screens', () {
    final app = _App()
      ..screen('/private')
      ..move(100);
    app.log.clear();
    app.move(100);
    expect(app.screens.single, isNot(contains('route')));
    // The next one is another screen: that name is not for what was on view.
    app.screen('/login');
    app.move(100);
    expect(app.screens.map((s) => s['route']), [null, '/login']);
  });

  test('the first screen takes the name found right after it shows', () {
    final app = _App()..move(200);
    final opened = app.log.current!.opened;
    app.screen('/home');
    app.move(200);
    expect(app.screens.single['route'], '/home');
    expect(app.log.current!.opened, opened);
    app.screen('/catalog');
    app.move(100);
    expect(app.screens.map((s) => s['route']), ['/home', '/catalog']);
  });

  test('the first screen may have a name before its first picture is told', () {
    final app = _App();
    final [first, second, third] = [
      for (var i = 0; i < 3; i++) app.engine.judged(),
    ];
    app.log.screen(
      '/home',
      at: app.now,
      firstFrame: third.number,
      painted: true,
    );
    app.log
      ..frame(first.asStart)
      ..frame(second)
      ..frame(third);
    final home = app.screens.single;
    expect(home['route'], '/home');
    expect(home['frames'], 3);
    // The start of the app says how long it took to open.
    expect(home, isNot(contains('openMs')));
    expect(app.log.current!.at, first.began);
  });

  test(
    'what was on view before the session was cleared is not the next one',
    () {
      final app = _App()
        ..screen('/home')
        ..move(100);
      final late = app.engine.judged();
      app.log.clear();
      app.screen('/login');
      app.log.frame(late);
      expect(app.log.current!.opened, isNull);
    },
  );

  test('what an app shows before its first screen is not that screen', () {
    final app = _App()..move(200);
    app.engine.rest(2000);
    app.screen('/home');
    app.move(100);
    expect(app.screens.map((s) => s['route']), [null, '/home']);
  });
}
