import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/masking/mask_touches.dart';

import 'support/replay_rig.dart';

// A mask leaves the background of what it hides in view, and the key that is
// pressed glows. A picture taken then tells the digit without its number, and
// four of them tell the PIN.

const _digits = ['1', '2', '3', '4', '5', '6', '7', '8', '9'];

/// Keeps every picture as it is handed over, to look at it.
class _Album extends FakePhone {
  final List<({Uint8List pixels, int width})> pages = [];

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) {
    pages.add((pixels: Uint8List.fromList(rgba), width: width));
    return super.jpeg(rgba, width, height, quality: quality);
  }
}

void main() {
  late ReplayRig rig;
  late _Album album;

  tearDown(() => Nabrila.debugSetRuntime(null));

  Future<void> open(WidgetTester tester, Widget body) async {
    album = _Album();
    await (rig = ReplayRig(tester)).open(
      Scaffold(body: body),
      phone: album,
      platform: .android,
    );
  }

  Widget pad() => NabrilaMask(
    child: SizedBox(
      width: 300,
      height: 300,
      child: GridView.count(
        crossAxisCount: 3,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (final digit in _digits)
            InkWell(
              key: Key(digit),
              onTap: () {},
              splashFactory: InkRipple.splashFactory,
              child: Center(child: Text(digit)),
            ),
        ],
      ),
    ),
  );

  /// The color of [page] inside [spot], away from the text in its middle.
  List<int> colorAt(({Uint8List pixels, int width}) page, Rect spot) {
    final scale =
        page.width / rig.tester.getSize(find.byType(MaterialApp)).width;
    final x = ((spot.left + spot.width / 4) * scale).round();
    final y = ((spot.top + spot.height / 4) * scale).round();
    final at = (y * page.width + x) * 4;
    return page.pixels.sublist(at, at + 3);
  }

  /// The keys that look different from the others in any picture.
  Set<String> lit(WidgetTester tester) {
    final spots = {
      for (final digit in _digits)
        digit: tester.getRect(find.byKey(Key(digit))),
    };
    return {
      for (final page in album.pages)
        for (final digit in _digits)
          if (_digits
              .where((other) => other != digit)
              .every(
                (other) => !_same(
                  colorAt(page, spots[digit]!),
                  colorAt(page, spots[other]!),
                ),
              ))
            digit,
    };
  }

  testWidgets('a PIN cannot be read from the key that glows', (tester) async {
    await open(tester, Center(child: pad()));
    await rig.play(1500);
    for (final gap in const [140, 400, 1100]) {
      album.pages.clear();
      for (final digit in const ['2', '5', '8', '1']) {
        final finger = await tester.startGesture(
          tester.getCenter(find.byKey(Key(digit))),
        );
        await rig.play(100);
        await finger.up();
        await rig.play(gap);
      }
      await rig.play(1500);
      expect(album.pages, isNotEmpty, reason: 'the pad at rest is pictured');
      expect(lit(tester), isEmpty, reason: 'one key every ${gap + 100} ms');
    }
  });

  testWidgets('what came with the last key is not told before it', (
    tester,
  ) async {
    final typed = ValueNotifier(0);
    await open(
      tester,
      Column(
        children: [
          ValueListenableBuilder(
            valueListenable: typed,
            builder: (_, count, _) => Text('•' * count),
          ),
          GestureDetector(
            onTap: () => typed.value++,
            child: const NabrilaMask(
              child: SizedBox(height: 200, width: 300, child: Text('5')),
            ),
          ),
        ],
      ),
    );
    await rig.play(1500);
    final before = rig.now;
    var last = 0;
    for (var i = 0; i < 4; i++) {
      await tester.tapAt(const Offset(100, 100));
      last = rig.now;
      await rig.play(400);
    }
    await rig.play(1500);
    final after = [
      for (final picture in rig.recorder.frames)
        if (picture.at.difference(rig.start).inMilliseconds > before) picture,
    ];
    final first = after.first;
    final glow = MaskTouches.glow.inMilliseconds;
    expect(
      first.at.difference(rig.start).inMilliseconds,
      inInclusiveRange(last + glow, last + glow + 250),
      reason: 'as soon as nothing glows',
    );
    expect(
      first.changedAt!.difference(rig.start).inMilliseconds,
      greaterThanOrEqualTo(last),
      reason: 'the fourth dot was not there from the first key on',
    );
  });

  testWidgets('a page that scrolls from a masked card is pictured all along', (
    tester,
  ) async {
    await open(
      tester,
      ListView(
        children: [
          NabrilaMask(
            child: InkWell(
              onTap: () {},
              // Long enough to be on view until the end.
              child: Column(
                children: [
                  for (var i = 0; i < 40; i++)
                    SizedBox(height: 90, child: Text('Payment $i')),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    await rig.play(1500);
    final from = rig.now;
    final finger = await tester.startGesture(const Offset(200, 280));
    for (var i = 0; i < 40; i++) {
      await finger.moveBy(const Offset(0, -14));
      await rig.play(16);
    }
    final during = rig.pictures().where((at) => at > from).length;
    await finger.up();
    await rig.play(1500);
    expect(during, greaterThanOrEqualTo(1));
  });

  // A screen reader and a keyboard press a key with no finger on the screen.
  testWidgets('a PIN typed with no finger', (tester) async {
    Future<void> typed(Future<void> Function(String digit) press) async {
      album.pages.clear();
      for (final digit in const ['2', '5', '8', '1']) {
        await press(digit);
        await rig.play(1100);
      }
      expect(album.pages, isNotEmpty, reason: 'the replay goes on');
      expect(lit(tester), isEmpty);
    }

    await open(
      tester,
      Column(children: [pad(), const CircularProgressIndicator()]),
    );
    await rig.play(1500);
    tester.platformDispatcher.semanticsEnabledTestValue = true;
    addTearDown(tester.platformDispatcher.clearSemanticsEnabledTestValue);
    await typed(
      (digit) async => tester.semantics.tap(find.semantics.byLabel(digit)),
    );

    tester.platformDispatcher.semanticsEnabledTestValue = false;
    await typed((digit) async {
      Focus.of(tester.element(find.text(digit))).requestFocus();
      await rig.play(16);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    });
  });

  testWidgets('a finger that never leaves a mask does not end the replay', (
    tester,
  ) async {
    await open(
      tester,
      Column(children: [pad(), const CircularProgressIndicator()]),
    );
    await rig.play(1500);
    final at = rig.now;
    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('5'))),
    );
    await rig.play(MaskTouches.longestWait.inMilliseconds - 500);
    // By their time: one from before the finger may be handed over after it.
    expect(rig.pictures().where((t) => t > at), isEmpty);
    album.pages.clear();
    await rig.play(3000);
    expect(album.pages, isNotEmpty);
    expect(lit(tester), isEmpty, reason: 'the whole pad is covered');
    await finger.up();
    await rig.play(500);
  });

  testWidgets('nobody waits for a mask that is no longer there', (
    tester,
  ) async {
    await open(
      tester,
      Builder(
        builder: (context) => GestureDetector(
          onTap: () => Navigator.of(context).push(
            PageRouteBuilder<void>(
              transitionDuration: Duration.zero,
              pageBuilder: (_, _, _) =>
                  const Scaffold(body: Center(child: Text('Receipt'))),
            ),
          ),
          child: const NabrilaMask(child: SizedBox.expand(child: Text('5'))),
        ),
      ),
    );
    await rig.play(1500);
    final at = rig.now;
    await tester.tapAt(const Offset(200, 200));
    await rig.play(700);
    expect(rig.pictures().where((t) => t > at), isNotEmpty);
  });
}

bool _same(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if ((a[i] - b[i]).abs() > 2) return false;
  }
  return true;
}
