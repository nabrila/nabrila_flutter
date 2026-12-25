import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/replay/replay_motion.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

import 'support/open_envelope.dart';
import 'support/replay_rig.dart';

// What the replay measures between two pictures, through the scope an app
// really has: the numbers of the report against where things were on screen.

void main() {
  late ReplayRig rig;

  tearDown(() => Nabrila.debugSetRuntime(null));

  Future<void> open(
    WidgetTester tester,
    Widget home, {
    TargetPlatform platform = TargetPlatform.iOS,
    FakePhone? phone,
  }) async {
    rig = ReplayRig(tester);
    await rig.open(home, platform: platform, phone: phone);
    expect(rig.recorder.frames, isNotEmpty);
  }

  testWidgets('a list on the move is where the phone showed it', (
    tester,
  ) async {
    await open(tester, Scaffold(body: _list()));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final height =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final seen = <int, double>{};

    await tester.fling(find.byType(ListView), const Offset(0, -300), 2400);
    await rig.play(1600, () => seen[rig.now] = position.pixels);

    final scroll = rig.scrolls().single;
    expect(scroll['axis'], 'y');
    expect(scroll['box'], [0, 0, 10000, 10000]);
    final points = scroll['points']! as List<int>;
    expect(points.length / 2, lessThan(seen.length * 0.7));
    for (final MapEntry(key: t, value: pixels) in seen.entries) {
      // Four parts in ten thousand of the screen: a quarter of a pixel.
      expect(valueAt(points, 1, 0, t) / 10000 * height, closeTo(pixels, 0.4));
    }
    expect((rig.motion()!['touches']! as List), hasLength(1));
  });

  testWidgets('a list starts after the picture that shows it at rest', (
    tester,
  ) async {
    await open(tester, Scaffold(body: rows('Row')));
    await tester.binding.delayed(const Duration(milliseconds: 200));
    // The frame took long to make: its picture says a later time than it.
    rig.recorder.interaction(tap: true);
    rig.busy = const Duration(milliseconds: 13);
    await tester.pump(frame);
    final painted = rig.now;
    rig.busy = Duration.zero;
    await tester.binding.delayed(const Duration(milliseconds: 13));
    for (var i = 0; i < 20 && rig.pictures().isEmpty; i++) {
      await rig.real();
    }
    final picture = rig.pictures().single;
    expect(picture, painted + 13);
    final finger = await tester.startGesture(const Offset(400, 400));
    await finger.moveBy(const Offset(0, -30));
    await finger.moveBy(const Offset(0, -90));
    await rig.play(200);
    await finger.up();
    await rig.play(16);

    final points = rig.scrolls().single['points'];
    expect(valueAt(points, 1, 0, picture), 0);
    expect(valueAt(points, 1, 0, picture + 16), greaterThan(1000));
  });

  testWidgets('the same list keeps its number, another one gets its own', (
    tester,
  ) async {
    await open(
      tester,
      Scaffold(
        body: Column(
          children: [
            SizedBox(
              height: 120,
              child: ListView(
                key: const Key('across'),
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = 0; i < 30; i++)
                    SizedBox(width: 90, child: Text('$i')),
                ],
              ),
            ),
            Expanded(child: _list()),
          ],
        ),
      ),
    );
    for (final (key, by) in [
      ('down', const Offset(0, -200)),
      ('across', const Offset(-200, 0)),
      ('down', const Offset(0, -200)),
    ]) {
      await tester.timedDrag(
        find.byKey(Key(key)),
        by,
        const Duration(milliseconds: 200),
      );
      await rig.play(1800);
    }

    final scrolls = rig.scrolls();
    expect([for (final s in scrolls) s['axis']], ['y', 'x', 'y']);
    expect(scrolls[0]['id'], scrolls[2]['id']);
    expect(scrolls[1]['id'], isNot(scrolls[0]['id']));
    expect((scrolls[1]['box']! as List)[3], 2000, reason: '120 of 600 points');
  });

  testWidgets('nothing of a finger or a list under a mask', (tester) async {
    await open(
      tester,
      Scaffold(
        body: Column(
          children: [
            SizedBox(height: 200, child: NabrilaMask(child: _list())),
            const TextField(),
          ],
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'a word ' * 60);
    await rig.play(200);
    await tester.timedDrag(
      find.byKey(const Key('down')),
      const Offset(0, -150),
      const Duration(milliseconds: 200),
    );
    await rig.play(400);

    expect(rig.motion(), isNull);
  });

  testWidgets('a page slides in over the one it leaves', (tester) async {
    await open(tester, const Scaffold(body: Text('Home')));
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    final seen = <int, double>{};

    rig.navigator().push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(key: Key('next'))),
    );
    await rig.play(700, () {
      final next = find.byKey(const Key('next'));
      if (next.evaluate().isNotEmpty && rig.recorder.motion.screenMoving) {
        seen[rig.now] = tester.getTopLeft(next).dx;
      }
    });

    final move = rig.moves().single;
    expect(move['way'], 'in');
    expect(move['box'], [0, 0, 10000, 10000]);
    expect(seen.length, greaterThan(10));
    final top = move['top']! as List<int>;
    for (final MapEntry(key: t, value: x) in seen.entries) {
      expect(valueAt(top, 4, 0, t) / 10000 * width, closeTo(x, 0.6));
    }
    final under = move['under']! as List<int>;
    expect(valueAt(under, 4, 0, 0), closeTo(0, 400), reason: 'one frame in');
    expect(
      valueAt(under, 4, 0, 5000),
      closeTo(-3333, 5),
      reason: 'the parallax',
    );
  });

  testWidgets('a sheet comes up over a darkened screen, and goes', (
    tester,
  ) async {
    await open(tester, const Scaffold(body: Text('Home')));
    showModalBottomSheet<void>(
      context: tester.element(find.text('Home')),
      // Material versions use different default scrims. Measure a known opacity.
      barrierColor: Colors.black54,
      builder: (_) => const SizedBox(height: 240, width: double.infinity),
    );
    await rig.play(600);
    // The library picks how dark it is, and changes it between versions.
    final barrier = tester.widgetList<ModalBarrier>(find.byType(ModalBarrier));
    final dark = barrier.last.color!.a * 1000;
    expect(dark, greaterThan(200));
    rig.navigator().pop();
    await rig.play(600);

    final [up, down] = rig.moves();
    expect((up['way'], down['way']), ('in', 'out'));
    // 240 of the 600 points of the screen, at the bottom.
    expect((up['box']! as List)[1], closeTo(6000, 20));
    expect((up['box']! as List)[3], closeTo(4000, 20));
    expect(valueAt(up['top']!, 4, 1, 0), greaterThan(8500));
    expect(valueAt(up['top']!, 4, 1, 9000), closeTo(6000, 20));
    expect(valueAt(up['dim']!, 1, 0, 9000), closeTo(dark, 3));
    expect(down['box'], up['box'], reason: 'where it rested');
    expect(valueAt(down['dim']!, 1, 0, 9000), closeTo(0, 60));
  });

  testWidgets('a dialog fades in where it stays', (tester) async {
    await open(
      tester,
      const Scaffold(body: Text('Home')),
      platform: TargetPlatform.android,
    );
    showDialog<void>(
      context: tester.element(find.text('Home')),
      builder: (_) => const AlertDialog(title: Text('Sure?')),
    );
    await rig.play(500);

    final move = rig.moves().single;
    final box = move['box']! as List;
    final shown = tester.getRect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Material),
      ),
    );
    expect(box, [
      (shown.left / 800 * 10000).round(),
      (shown.top / 600 * 10000).round(),
      (shown.width / 800 * 10000).round(),
      (shown.height / 600 * 10000).round(),
    ], reason: 'the dialog, not the space that centers it');
    final top = move['top']! as List<int>;
    expect(valueAt(top, 4, 3, 0), lessThan(300));
    expect(valueAt(top, 4, 3, 9000), 1000);
  });

  testWidgets('the back gesture is measured, unless it is let go', (
    tester,
  ) async {
    await open(tester, const Scaffold(body: Text('Home')));
    rig.navigator().push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(key: Key('next'))),
    );
    await rig.play(700);

    Future<void> pull(double dx) async {
      final finger = await tester.startGesture(const Offset(4, 300));
      for (var x = 0.0; x < dx; x += 20) {
        await finger.moveBy(const Offset(20, 0));
        await rig.play(16);
      }
      await finger.up();
      await rig.play(700);
    }

    await pull(120);
    expect(find.byKey(const Key('next')), findsOneWidget);
    expect(rig.moves(), hasLength(1), reason: 'only the push');

    await pull(600);
    expect(find.byKey(const Key('next')), findsNothing);
    final moves = rig.moves();
    expect(moves, hasLength(2));
    expect(moves.last['way'], 'out');
    expect(moves.last['box'], [0, 0, 10000, 10000], reason: 'where it rested');
    expect(valueAt(moves.last['top']!, 4, 0, 90000), greaterThan(9000));
  });

  testWidgets('no picture half way between two screens, one as it stops', (
    tester,
  ) async {
    await open(tester, const Scaffold(body: Text('Home')));
    rig.navigator().push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Next')),
      ),
    );
    await rig.play(1000);

    final top = rig.moves().single['top']! as List<int>;
    final from = top.first;
    final to =
        from +
        [for (var i = 5; i < top.length; i += 5) top[i]]
            .fold(0, (a, b) => a + b);
    expect(to - from, greaterThan(200));
    final taken = rig.pictures();
    expect(taken.where((t) => t > from && t < to), isEmpty);
    expect(taken.where((t) => t >= to && t <= to + 120), isNotEmpty);
  });

  testWidgets('a screen that never stops moving does not stop the pictures', (
    tester,
  ) async {
    await open(tester, const Scaffold(body: Text('Home')));
    rig.navigator().push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(seconds: 20),
        pageBuilder: (_, _, _) => const Scaffold(body: Text('Slow')),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
    await rig.play(1400);
    final before = rig.recorder.frames.length;
    await rig.play(1600);
    expect(rig.recorder.frames.length, greaterThan(before));
    // Nobody can tell when it ends, so nothing is said of it.
    await rig.play(1500);
    expect(rig.recorder.motion.screenMoving, isFalse);
    expect(rig.moves(), isEmpty);
  });

  testWidgets('pictures of a list on the move overlap', (tester) async {
    await open(tester, Scaffold(body: _list()));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    // Two screens and a half per second.
    position.animateTo(
      3000,
      duration: const Duration(seconds: 2),
      curve: Curves.linear,
    );
    await rig.play(2200);

    final points = rig.scrolls().single['points']! as List<int>;
    final places = [
      for (final t in rig.pictures()) valueAt(points, 1, 0, t) / 10000,
    ];
    expect(places.length, greaterThan(5));
    for (var i = 1; i < places.length; i++) {
      expect(places[i] - places[i - 1], lessThan(1));
    }
  });

  testWidgets('a phone that struggles keeps the pictures nobody can guess', (
    tester,
  ) async {
    rig = ReplayRig(tester);
    await rig.open(
      Scaffold(body: _list()),
      phone: FakePhone(state: const Signals(thermal: 2)),
    );
    expect(rig.recorder.mode.intervalMs, 4000);
    await rig.play(4200);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final height = position.viewportDimension;
    final from = rig.now;
    position.animateTo(
      9000,
      duration: const Duration(seconds: 6),
      curve: Curves.linear,
    );
    await rig.play(6200);
    final onTheMove = [
      for (final t in rig.pictures())
        if (t > from && t < from + 6000) t,
    ];
    // Every part of the first second, what a fling lasts, is in a picture.
    final fling = onTheMove.where((t) => t < from + 1000).toList();
    expect(fling.length, inInclusiveRange(3, 4));
    expect((fling.first - from) * 1.5, lessThan(height));
    for (var i = 1; i < fling.length; i++) {
      final gap = fling[i] - fling[i - 1];
      expect(gap * 1.5, lessThan(height));
      expect(gap, greaterThanOrEqualTo(300));
    }
    // And one that never stops goes back to one a second, not one every four.
    final later = onTheMove.where((t) => t > from + 2000).toList();
    expect(later.length, inInclusiveRange(3, 5));
    for (var i = 1; i < later.length; i++) {
      expect(later[i] - later[i - 1], greaterThan(900));
    }

    await rig.play(1200);
    rig.navigator().push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Next')),
      ),
    );
    final pushed = rig.now;
    await rig.play(1600);
    expect(rig.pictures().where((t) => t > pushed + 200), hasLength(1));
  });

  testWidgets('a picture says when what it shows appeared', (tester) async {
    final text = ValueNotifier('one');
    await open(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: text,
          builder: (_, value, _) => Text(value),
        ),
      ),
    );
    await rig.play(500);
    text.value = 'two';
    await tester.pump(frame);
    final changed = tester.binding.clock.now();
    await rig.play(1500);

    final picture = rig.recorder.frames.last;
    expect(picture.changedAt, changed);
    expect(picture.at.isBefore(changed), isFalse);
  });

  testWidgets('what follows a spinner appeared when it stopped', (
    tester,
  ) async {
    final waiting = ValueNotifier(true);
    await open(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: waiting,
          builder: (_, value, _) => value
              ? const CircularProgressIndicator()
              : const Text('It failed'),
        ),
      ),
    );
    // Right after a picture, so the next one takes a while.
    final taken = rig.recorder.frames.length;
    while (rig.recorder.frames.length == taken) {
      await rig.play(16);
    }
    await rig.play(160);
    waiting.value = false;
    await tester.pump(frame);
    final failed = tester.binding.clock.now();
    await rig.play(1500);

    final said = rig.recorder.frames.last.changedAt!.difference(failed);
    expect(said.inMilliseconds, inInclusiveRange(0, 40));
    // The picture itself came well after what it shows.
    expect(
      rig.recorder.frames.last.at.difference(failed),
      greaterThan(stillness),
    );
  });

  testWidgets('what comes while something paints unseen is not told before', (
    tester,
  ) async {
    final text = ValueNotifier('one');
    final phone = LookingPhone();
    await open(
      tester,
      Scaffold(
        body: Column(
          children: [
            const _PaintsUnseen(),
            ValueListenableBuilder(
              valueListenable: text,
              builder: (_, value, _) => Text(value),
            ),
          ],
        ),
      ),
      phone: phone,
    );
    final looked = phone.looked;
    for (var i = 0; i < 8 && phone.looked < looked + 2; i++) {
      await rig.play(1000);
      await rig.real();
    }
    // It was looked at all along, and it was always the same.
    expect(phone.looked, greaterThanOrEqualTo(looked + 2));
    expect(rig.recorder.frames, hasLength(1));

    text.value = 'two';
    await tester.pump(frame);
    final changed = tester.binding.clock.now();
    for (var i = 0; i < 8 && rig.recorder.frames.length < 2; i++) {
      await rig.play(500);
      await rig.real();
    }
    final picture = rig.recorder.frames.last;
    expect(picture.at.isBefore(changed), isFalse);
    final said = picture.changedAt;
    expect(said == null || !said.isBefore(changed), isTrue, reason: '$said');
  });

  group('an answer of the network', () {
    late ValueNotifier<bool> paying;
    void answer([int status = 402]) => rig.runtime.recordHttp(
      method: 'POST',
      url: Uri.parse('https://api.test/pay'),
      statusCode: status,
      duration: const Duration(milliseconds: 900),
    );

    /// A page that spins, a while after its last picture.
    Future<void> spin(WidgetTester tester) async {
      paying = ValueNotifier(true);
      await open(
        tester,
        Scaffold(
          body: Column(
            children: [
              // Goes on painting after the answer, so nothing says it is over.
              const CircularProgressIndicator(),
              ValueListenableBuilder(
                valueListenable: paying,
                builder: (_, value, _) =>
                    value ? const SizedBox() : const Text('It failed'),
              ),
            ],
          ),
        ),
      );
      final taken = rig.recorder.frames.length;
      while (rig.recorder.frames.length == taken) {
        await rig.play(16);
      }
      await rig.play(160);
    }

    testWidgets('is pictured as soon as the app can have shown it', (
      tester,
    ) async {
      await spin(tester);
      final before = rig.pictures().last;
      answer();
      paying.value = false;
      final answered = rig.now;
      await rig.play(400);

      final [seen] = rig.pictures().where((t) => t > before).toList();
      expect(seen - answered, inInclusiveRange(80, 200));
    });

    testWidgets('that comes again and again does not fill the replay', (
      tester,
    ) async {
      await spin(tester);
      final before = rig.pictures().last;
      for (var i = 0; i < 20; i++) {
        answer(200);
        await rig.play(100);
      }
      final taken = rig.pictures().where((t) => t > before).length;
      expect(taken, inInclusiveRange(2, 6), reason: 'in two seconds');
    });

    testWidgets('of an app that shows nothing asks for no picture', (
      tester,
    ) async {
      await open(tester, const Scaffold(body: Text('Still')));
      final taken = rig.recorder.frames.length;
      answer(200);
      await rig.play(1500);
      expect(rig.recorder.frames.length, taken);
    });
  });

  testWidgets('an app that never stops painting does not say when', (
    tester,
  ) async {
    await open(tester, const Scaffold(body: CircularProgressIndicator()));
    // A busy computer takes longer with each picture.
    for (var i = 0; i < 8 && rig.pictures().length < 2; i++) {
      await rig.play(1000);
      await rig.real();
    }
    expect(rig.pictures().length, greaterThan(1));
    expect(rig.recorder.frames.last.changedAt, isNull);
  });

  testWidgets('the report carries the movement and nothing is lost of it', (
    tester,
  ) async {
    await open(tester, Scaffold(body: _list()));
    await tester.fling(find.byType(ListView), const Offset(0, -300), 2400);
    await rig.play(800);

    final take = rig.recorder.takeFor(rig.start)!;
    final opened = await tester.runAsync(() async {
      final sealed = await sealReport(
        manifest: {'schemaVersion': 1, 'events': <Object>[]},
        png: Uint8List(10),
        replay: take,
      );
      return openEnvelope(sealed.envelope, sealed.key);
    });
    final replay = opened!.manifest['replay']! as Map<String, Object?>;
    expect(replay['motion'], take.motion);
    expect((replay['frames']! as List).first, containsPair('tMs', isA<int>()));
  });

  testWidgets('pictures and movement count from the same millisecond', (
    tester,
  ) async {
    await open(tester, Scaffold(body: _list()));
    // The clock of a phone gives an event some part of the way through one.
    final event = rig.recorder.frames.first.at.subtract(
      const Duration(microseconds: 400),
    );
    final origin = rig.recorder.takeFor(event)!.origin;
    expect(origin.microsecond, 0);
    expect(event.difference(origin).inMicroseconds, 600);
  });

  test('a long session keeps the newest movements', () {
    var clock = DateTime(2026);
    final box = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints.tightFor(
        width: 400,
        height: 800,
      ),
    )..layout(const BoxConstraints());
    final motion = ReplayMotion(clock: () => clock, root: () => box);
    for (var finger = 0; finger < 400; finger++) {
      motion.touchDown(
        PointerDownEvent(
          pointer: finger,
          timeStamp: Duration(milliseconds: finger * 1000),
        ),
        const Offset(200, 400),
      );
      for (var i = 1; i < 60; i++) {
        motion.touchMove(
          PointerMoveEvent(
            pointer: finger,
            timeStamp: Duration(milliseconds: finger * 1000 + i * 16),
          ),
          Offset(200 + (i.isEven ? 40 : -40), 400),
        );
      }
      motion.touchUp(
        PointerUpEvent(
          pointer: finger,
          timeStamp: Duration(milliseconds: finger * 1000 + 960),
        ),
      );
      clock = clock.add(const Duration(seconds: 1));
    }
    final touches =
        motion.toJson(DateTime(2026), from: DateTime(2026))!['touches']!
            as List;
    final numbers = touches.fold<int>(0, (sum, t) => sum + (t as List).length);
    expect(numbers, lessThanOrEqualTo(ReplayMotion.maxNumbers));
    expect(numbers, greaterThan(ReplayMotion.maxNumbers - 200));
    expect((touches.last as List).first, greaterThan(395000));
  });
}

/// Paints in every frame and always looks the same, as a video or a map does
/// behind what covers it.
class _PaintsUnseen extends StatefulWidget {
  const _PaintsUnseen();

  @override
  State<_PaintsUnseen> createState() => _PaintsUnseenState();
}

class _PaintsUnseenState extends State<_PaintsUnseen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(40, 40), painter: _Unseen(_beat));
}

class _Unseen extends CustomPainter {
  _Unseen(Animation<double> beat) : super(repaint: beat);

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawRect(Offset.zero & size, Paint());

  @override
  bool shouldRepaint(_Unseen old) => true;
}

Widget _list() => ListView.builder(
  key: const Key('down'),
  itemExtent: 80,
  itemCount: 200,
  itemBuilder: (_, i) => Text('Row $i'),
);
