// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Scene, SemanticsUpdate;

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/replay/screen_place.dart';

import 'support/replay_rig.dart';

// Apps do odd things while they are being recorded: they drop pages half way,
// jump, turn, freeze, go away. Whatever they do, the replay says what was
// seen, keeps nothing of theirs and never gets stuck.

void main() {
  late ReplayRig rig;

  setUp(SdkGuard.restart);
  tearDown(() => Nabrila.debugSetRuntime(null));

  Future<void> open(
    WidgetTester tester,
    Widget? home, {
    Widget? app,
    TargetPlatform platform = TargetPlatform.iOS,
    FakePhone? phone,
  }) => (rig = ReplayRig(
    tester,
  )).open(home, app: app, platform: platform, phone: phone);

  MaterialPageRoute<void> page(Widget body) =>
      MaterialPageRoute<void>(builder: (_) => Scaffold(body: body));

  group('nothing of the app is kept', () {
    for (final records in [true, false]) {
      testWidgets('of a phone that ${records ? 'records' : 'cannot record'}', (
        tester,
      ) async {
        final seen = <WeakReference<Object>>[];
        await open(
          tester,
          const Scaffold(body: Text('Home')),
          phone: FakePhone(records: records),
        );
        for (var i = 0; i < 6; i++) {
          rig.navigator().push(page(_Heavy(seen)));
          await rig.play(600);
          await tester.fling(
            find.byType(ListView),
            const Offset(0, -200),
            2000,
          );
          await rig.play(100);
          rig.navigator().pop();
          await rig.play(600);
        }
        // On a slow machine the last page may outlive the first rounds with
        // nobody holding it. One that is really kept outlives them all.
        bool kept() => seen.any((page) => page.target != null);
        for (var round = 0; round < 10 && (round == 0 || kept()); round++) {
          await tester.runAsync(() => forceGC(fullGcCycles: 3));
        }
        expect(seen, hasLength(6));
        expect(seen.where((page) => page.target != null), isEmpty);
        expect(rig.moves(), hasLength(records ? 12 : 0));
      });
    }
  });

  group('numbers that are not', () {
    test('a length without end is still a number', () {
      expect(unitsOf(double.infinity, 400), 1e12);
      expect(unitsOf(double.maxFinite, 400), 1e12);
      expect(unitsOf(double.negativeInfinity, 400), -1e12);
      expect(unitsOf(double.nan, 400), 0);
      expect(unitsOf(200, 400), 5000);
    });

    testWidgets('a banner that turns by itself in a tab kept alive', (
      tester,
    ) async {
      await open(
        tester,
        null,
        app: MaterialApp(
          home: DefaultTabController(
            length: 2,
            child: Scaffold(
              appBar: AppBar(
                bottom: const TabBar(
                  tabs: [
                    Tab(text: 'A'),
                    Tab(text: 'B'),
                  ],
                ),
              ),
              body: const TabBarView(
                children: [
                  _BannerTab(),
                  Center(child: Text('two')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('B'));
      await rig.play(3000);
      expect(SdkGuard.errors, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('screens', () {
    testWidgets('a tab left half way through a push says nothing of it', (
      tester,
    ) async {
      final tab = ValueNotifier(0);
      final navigators = [
        GlobalKey<NavigatorState>(),
        GlobalKey<NavigatorState>(),
      ];
      await open(
        tester,
        ValueListenableBuilder(
          valueListenable: tab,
          builder: (_, now, _) => Stack(
            children: [
              for (var i = 0; i < 2; i++)
                Offstage(
                  offstage: now != i,
                  child: TickerMode(
                    enabled: now == i,
                    child: Navigator(
                      key: navigators[i],
                      onGenerateRoute: (_) => page(rows('tab $i')),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      await rig.play(1200);
      navigators[0].currentState!.push(page(const Text('detail')));
      await rig.play(150);
      expect(rig.recorder.motion.screenMoving, isTrue);
      tab.value = 1;
      await rig.play(1200);
      expect(rig.recorder.motion.screenMoving, isFalse);
      expect(rig.moves(), isEmpty);

      // A tap is what makes the SDK look for the screen on view.
      await tester.tapAt(const Offset(400, 500));
      await rig.play(500);
      navigators[1].currentState!.push(page(const Text('other')));
      await rig.play(700);
      expect(rig.moves().single['way'], 'in');
    });

    testWidgets('a page closed as it came in rests on the whole screen', (
      tester,
    ) async {
      await open(tester, Scaffold(body: rows('home')));
      rig.navigator().push(page(const Text('second')));
      await rig.play(160);
      rig.navigator().pop();
      await rig.play(700);
      final move = rig.moves().single;
      expect(move['way'], 'out');
      expect(move['box'], [0, 0, 10000, 10000]);
    });

    testWidgets('one page over another that was still coming in', (
      tester,
    ) async {
      await open(tester, const Scaffold(body: Text('home')));
      rig.navigator().push(page(const Text('second')));
      await rig.play(160);
      rig.navigator().push(page(const Text('third')));
      await rig.play(700);
      expect(rig.moves(), hasLength(2));
      for (final move in rig.moves()) {
        expect(move['way'], 'in');
        expect(move['box'], [0, 0, 10000, 10000]);
      }
    });

    testWidgets(
      'a transition that cannot be measured is not said to be still',
      (tester) async {
        // It draws a picture of the page at another size: the page itself never
        // moves.
        await open(
          tester,
          const Scaffold(body: Text('home')),
          platform: TargetPlatform.windows,
        );
        rig.navigator().push(page(const Text('second')));
        await rig.play(700);
        expect(find.text('second'), findsOneWidget);
        expect(rig.moves(), isEmpty);
      },
    );

    testWidgets('no picture half way after a button held for long', (
      tester,
    ) async {
      await open(
        tester,
        Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    Navigator.of(context).push(page(const Text('second'))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      final finger = await tester.startGesture(
        tester.getCenter(find.text('open')),
      );
      await rig.play(2000);
      await finger.up();
      final moving = <bool>[];
      await rig.play(400, () => moving.add(rig.recorder.motion.screenMoving));
      expect(moving, everyElement(isTrue));
      await rig.play(400);
      final top = pointsOf(rig.moves().single['top'], 4);
      expect(
        rig.pictures().where((t) => t > top.first[0] && t < top.last[0]),
        isEmpty,
      );
    });
  });

  group('lists', () {
    testWidgets('a finger that waits half way is seen to wait', (tester) async {
      await open(tester, Scaffold(body: rows('row')));
      final finger = await tester.startGesture(const Offset(400, 400));
      Future<void> pull() async {
        for (var i = 0; i < 8; i++) {
          await finger.moveBy(const Offset(0, -15));
          await rig.play(16);
        }
      }

      await pull();
      final from = rig.now;
      // Nothing moves, so nothing is painted.
      await tester.binding.delayed(const Duration(milliseconds: 900));
      final to = rig.now;
      await pull();
      await finger.up();
      await rig.play(300);

      final points = rig.scrolls().single['points'];
      final held = valueAt(points, 1, 0, from + 20);
      expect(held, greaterThan(1000));
      expect(valueAt(points, 1, 0, to - 20), closeTo(held, 4));
      expect(valueAt(points, 1, 0, to + 200), greaterThan(held + 1500));
    });

    testWidgets('a jump is seen as one', (tester) async {
      final list = ScrollController();
      await open(tester, Scaffold(body: rows('row', controller: list)));
      await rig.drag(const Offset(400, 400), const Offset(0, -300));
      await rig.play(1000);
      final before = list.offset;
      final at = rig.now;
      list.jumpTo(0);
      await rig.play(400);

      final [drag, jump] = rig.scrolls();
      expect(jump['id'], drag['id']);
      final points = pointsOf(jump['points'], 1);
      expect(points, hasLength(2));
      expect(points.first[1], closeTo(before / 600 * 10000, 1));
      expect(points.last[1], 0);
      expect(points.last[0] - points.first[0], 1);
      expect(points.last[0], closeTo(at, 1));
    });

    testWidgets('a jump right after a frame, as a chat does to show the last '
        'message, is seen too', (tester) async {
      final chat = ScrollController();
      await open(tester, Scaffold(body: rows('row', controller: chat)));
      SchedulerBinding.instance
        ..addPostFrameCallback((_) => chat.jumpTo(1200))
        ..scheduleFrame();
      final at = rig.now + frame.inMilliseconds;
      await rig.play(400);

      final points = pointsOf(rig.scrolls().single['points'], 1);
      expect([for (final p in points) p[1]], [0, 20000]);
      expect([for (final p in points) p[0]], [at, at + 1]);
    });

    testWidgets('a strip that moves by jumps is one movement', (tester) async {
      final news = ScrollController();
      await open(
        tester,
        Scaffold(
          body: Column(
            children: [
              SizedBox(
                height: 40,
                child: rows('news', controller: news, axis: Axis.horizontal),
              ),
              Expanded(child: rows('row')),
            ],
          ),
        ),
      );
      await rig.drag(const Offset(400, 400), const Offset(0, -300));
      await rig.play(600);
      for (var i = 0; i < 260; i++) {
        news.jumpTo(news.offset + 1);
        await tester.pump(frame);
      }
      expect([for (final s in rig.scrolls()) s['axis']], ['y', 'x']);
      final points = rig.scrolls().last['points'];
      expect(valueAt(points, 1, 0, 1 << 30), closeTo(260 / 800 * 10000, 4));
      // It holds back no picture: nobody is scrolling.
      expect(rig.recorder.motion.scrolling, isFalse);
    });

    testWidgets('one still going when a later one had ended is kept', (
      tester,
    ) async {
      final slow = ScrollController();
      await open(
        tester,
        Scaffold(
          body: Column(
            children: [
              SizedBox(
                height: 60,
                child: rows('news', controller: slow, axis: Axis.horizontal),
              ),
              Expanded(child: rows('row')),
            ],
          ),
        ),
      );
      slow.animateTo(
        6000,
        duration: const Duration(seconds: 60),
        curve: Curves.linear,
      );
      await rig.play(200);
      await rig.drag(const Offset(400, 400), const Offset(0, -100));
      await rig.play(1000);
      final from = tester.binding.clock.now();
      await rig.play(500);
      final late = rig.recorder.motion.toJson(from, from: from);
      expect((late!['scrolls']! as List).single, containsPair('axis', 'x'));
      slow.jumpTo(0);
      await rig.play(48);
    });

    testWidgets('an app that keeps the end of a scroll to itself', (
      tester,
    ) async {
      await open(
        tester,
        Scaffold(
          body: NotificationListener<ScrollEndNotification>(
            onNotification: (_) => true,
            child: rows('row'),
          ),
        ),
      );
      await rig.drag(const Offset(400, 400), const Offset(0, -300));
      await rig.play(600);
      expect(rig.recorder.motion.scrolling, isFalse);
      expect(rig.scrolls(), hasLength(1));
      final last = pointsOf(rig.scrolls().single['points'], 1).last;
      expect(last[0], lessThan(rig.now - 400), reason: 'it ended when it did');
    });

    testWidgets('an app drawn at another size', (tester) async {
      await open(
        tester,
        null,
        app: FittedBox(
          child: SizedBox(
            width: 1600,
            height: 1200,
            child: MaterialApp(home: Scaffold(body: rows('row'))),
          ),
        ),
      );
      double top() => tester.getTopLeft(find.text('row 10')).dy;
      final before = top();
      await rig.drag(const Offset(400, 400), const Offset(0, -150));
      await rig.play(400);
      expect(
        valueAt(rig.scrolls().single['points'], 1, 0, 1 << 30),
        closeTo((before - top()) / 600 * 10000, 3),
      );
    });

    testWidgets('a wheel laid on its side', (tester) async {
      await open(
        tester,
        Scaffold(
          body: Center(
            child: SizedBox(
              height: 100,
              child: RotatedBox(
                quarterTurns: -1,
                child: ListWheelScrollView(
                  itemExtent: 60,
                  children: [
                    for (var i = 0; i < 40; i++)
                      RotatedBox(quarterTurns: 1, child: Text('$i')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      double left() => tester.getCenter(find.text('2')).dx;
      final before = left();
      await rig.drag(const Offset(400, 300), const Offset(-120, 0));
      await rig.play(400);
      final wheel = rig.scrolls().single;
      expect(wheel['axis'], 'x');
      // It is drawn round, so not every row moves the same.
      expect(
        valueAt(wheel['points'], 1, 0, 1 << 30),
        closeTo((before - left()) / 800 * 10000, 20),
      );
    });

    testWidgets('a header that folds as the list scrolls', (tester) async {
      final list = ScrollController();
      await open(
        tester,
        Scaffold(
          body: AnimatedBuilder(
            animation: list,
            builder: (_, body) => Column(
              children: [
                SizedBox(
                  height: list.hasClients
                      ? (240 - list.offset / 2).clamp(40, 240)
                      : 240,
                ),
                Expanded(child: body!),
              ],
            ),
            child: rows('row', controller: list),
          ),
        ),
      );
      final seen = <int, double>{};
      final finger = await tester.startGesture(const Offset(400, 500));
      for (var i = 0; i < 60; i++) {
        await finger.moveBy(const Offset(0, -5));
        await rig.play(16, () => seen[rig.now] = list.offset);
      }
      await rig.play(120);
      await finger.up();
      await rig.play(400);

      final tracks = rig.scrolls();
      expect(tracks.length, inInclusiveRange(3, 6));
      expect({for (final t in tracks) t['id']}, hasLength(1));
      final boxes = [for (final t in tracks) (t['box']! as List<int>)[1]];
      expect(boxes.first, greaterThan(boxes.last));
      for (final MapEntry(key: t, value: offset) in seen.entries) {
        final track = tracks.lastWhere(
          (s) => pointsOf(s['points'], 1).first[0] <= t,
        );
        expect(
          valueAt(track['points'], 1, 0, t) / 10000 * 600,
          closeTo(offset, 0.5),
        );
      }
    });

    testWidgets('a turn of the phone in the middle of a fling', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      addTearDown(tester.view.reset);
      await open(tester, Scaffold(body: rows('row')));
      await tester.fling(find.text('row 5'), const Offset(0, -200), 5000);
      await rig.play(200);
      final turned = rig.now;
      tester.view.physicalSize = const Size(2400, 1200);
      await rig.play(1500);
      final [tall, wide] = rig.scrolls();
      expect(pointsOf(tall['points'], 1).last[0], closeTo(turned, 20));
      expect(pointsOf(wide['points'], 1).first[0], closeTo(turned, 40));
      expect(SdkGuard.errors, 0);
    });

    testWidgets('a banner below another page is let be', (tester) async {
      final banner = ScrollController();
      await open(tester, Scaffold(body: rows('home', controller: banner)));
      rig.navigator().push(page(rows('detail')));
      await rig.play(800);
      banner.animateTo(
        900,
        duration: const Duration(milliseconds: 300),
        curve: Curves.linear,
      );
      await rig.play(500);
      expect(rig.scrolls(), isEmpty);
      expect(rig.recorder.motion.scrolling, isFalse);
      rig.navigator().pop();
      await rig.play(800);
    });
  });

  // An error of the SDK is the app's trouble: after a few it turns itself off.
  testWidgets('a list that is left with a few rows while it flies', (
    tester,
  ) async {
    final count = ValueNotifier(200);
    await open(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: count,
          builder: (_, rows, _) => ListView.builder(
            itemCount: rows,
            itemBuilder: (_, i) => SizedBox(height: 50, child: Text('row $i')),
          ),
        ),
      ),
    );
    await tester.fling(find.byType(ListView), const Offset(0, -400), 6000);
    await rig.play(160);
    expect(rig.recorder.motion.scrolling, isTrue);
    count.value = 3;
    // It springs back to the few that are left.
    await rig.play(2500);
    expect(SdkGuard.errors, 0);
    expect(rig.recorder.motion.scrolling, isFalse);
  });

  testWidgets('a list in another window of the app', (tester) async {
    final list = ScrollController();
    await open(
      tester,
      null,
      app: MaterialApp(
        home: ViewAnchor(
          view: View(
            view: _SecondWindow(tester.view),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: MediaQuery(
                data: const MediaQueryData(size: Size(390, 844)),
                child: rows('row', controller: list),
              ),
            ),
          ),
          child: const Scaffold(body: Text('First')),
        ),
      ),
    );
    unawaited(
      list.animateTo(
        900,
        duration: const Duration(milliseconds: 300),
        curve: Curves.linear,
      ),
    );
    await rig.play(500);
    expect(SdkGuard.errors, 0);
    expect(rig.scrolls(), isEmpty);
  });

  testWidgets('the app goes away in the middle of a fling', (tester) async {
    await open(tester, Scaffold(body: rows('row')));
    await tester.fling(find.text('row 5'), const Offset(0, -200), 3000);
    await rig.play(160);
    final gone = rig.now;
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(rig.recorder.motion.scrolling, isFalse);
    await tester.binding.delayed(const Duration(seconds: 40));
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await rig.play(500);
    for (final scroll in rig.scrolls()) {
      final points = pointsOf(scroll['points'], 1);
      expect(
        points.last[0] <= gone || points.first[0] > gone + 39000,
        isTrue,
        reason: '$points',
      );
    }
  });
}

class _SecondWindow extends TestFlutterView {
  _SecondWindow(TestFlutterView first)
    : super(
        view: first,
        platformDispatcher: first.platformDispatcher,
        display: first.display,
      );

  @override
  int get viewId => 100;

  @override
  void render(Scene scene, {Size? size}) {}

  @override
  void updateSemantics(SemanticsUpdate update) {}
}

/// A page with something heavy in it, as a map or a photo editor would have.
class _Heavy extends StatefulWidget {
  const _Heavy(this.seen);

  final List<WeakReference<Object>> seen;

  @override
  State<_Heavy> createState() => _HeavyState();
}

class _HeavyState extends State<_Heavy> {
  final Uint8List _load = Uint8List(1024 * 1024);

  @override
  void initState() {
    super.initState();
    widget.seen.add(WeakReference(this));
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => _load[0]++,
    child: rows('row ${_load.length}'),
  );
}

/// What a shop has at the top of its home: pages that turn by themselves.
class _BannerTab extends StatefulWidget {
  const _BannerTab();

  @override
  State<_BannerTab> createState() => _BannerTabState();
}

class _BannerTabState extends State<_BannerTab>
    with AutomaticKeepAliveClientMixin {
  final PageController _pages = PageController();
  late final Timer _turn = Timer.periodic(
    const Duration(seconds: 1),
    (_) => _pages.nextPage(
      duration: const Duration(milliseconds: 300),
      curve: Curves.ease,
    ),
  );

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _turn;
  }

  @override
  void dispose() {
    _turn.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return PageView.builder(
      controller: _pages,
      itemBuilder: (_, i) => Text('banner $i'),
    );
  }
}
