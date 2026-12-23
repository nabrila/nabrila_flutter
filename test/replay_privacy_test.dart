import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';

import 'support/replay_rig.dart';

// Where a finger goes on something hidden tells what is hidden: the pattern
// that unlocks, the keys of a PIN. The report must carry neither the place of
// the tap nor the way of the finger, however the finger got there, and must
// not lose the taps that have nothing to do with it.

const _nowhere = {'xNorm': null, 'yNorm': null, 'targetHint': null};

/// Keeps the pixels of every picture as it is handed over.
class _Album extends FakePhone {
  final List<Uint8List> pictures = [];

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) {
    pictures.add(Uint8List.fromList(rgba));
    return super.jpeg(rgba, width, height, quality: quality);
  }
}

void main() {
  late ReplayRig rig;

  tearDown(() => Nabrila.debugSetRuntime(null));

  Future<void> open(WidgetTester tester, Widget home) =>
      (rig = ReplayRig(tester)).open(home);

  /// A pad of nine keys with room between them.
  Widget pad() => NabrilaMask(
    child: SizedBox(
      key: const Key('pad'),
      width: 300,
      height: 300,
      child: Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          for (var i = 1; i <= 9; i++)
            GestureDetector(
              onTap: () {},
              child: SizedBox(width: 70, height: 70, child: Text('$i')),
            ),
        ],
      ),
    ),
  );

  testWidgets('a finger that gets into a mask leaves no way at all', (
    tester,
  ) async {
    await open(
      tester,
      Scaffold(
        body: Column(
          children: [
            const SizedBox(height: 100, child: Text('Draw your pattern')),
            pad(),
          ],
        ),
      ),
    );
    final place = tester.getTopLeft(find.byKey(const Key('pad')));
    final finger = await tester.startGesture(place + const Offset(50, -40));
    await rig.play(48);
    await finger.moveBy(const Offset(10, 10));
    await rig.play(48);
    expect(rig.touches(), hasLength(1));

    for (final spot in const [Offset(50, 50), Offset(250, 50)]) {
      await finger.moveTo(place + spot);
      await rig.play(48);
    }
    expect(rig.touches(), isEmpty);

    await finger.moveTo(place + const Offset(50, -40));
    await finger.moveBy(const Offset(40, 0));
    await finger.up();
    await rig.play(48);
    expect(rig.touches(), isEmpty, reason: 'nor once it is out again');
    expect(rig.taps().single['xNorm'], isNotNull, reason: 'it began outside');
  });

  testWidgets('a mask that shows up below the finger', (tester) async {
    final hidden = ValueNotifier(false);
    await open(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: hidden,
          builder: (_, on, _) => on
              ? const NabrilaMask(child: SizedBox.expand())
              : const SizedBox.expand(child: ColoredBox(color: Colors.white)),
        ),
      ),
    );
    final finger = await tester.startGesture(const Offset(200, 200));
    await rig.play(48);
    hidden.value = true;
    await rig.play(48);
    await finger.moveBy(const Offset(40, 20));
    await finger.up();
    await rig.play(48);
    expect(rig.touches(), isEmpty);
  });

  testWidgets('the room between two keys belongs to the mask', (tester) async {
    await open(tester, Scaffold(body: Center(child: pad())));
    final place = tester.getTopLeft(find.byKey(const Key('pad')));
    await rig.drag(place + const Offset(82, 30), const Offset(24, 0));
    expect(rig.touches(), isEmpty);
    expect(rig.taps(), [_nowhere]);
  });

  testWidgets('a see-through layer over a mask gives nothing away', (
    tester,
  ) async {
    await open(
      tester,
      Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(
              child: NabrilaMask(child: ColoredBox(color: Colors.white)),
            ),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (_) {},
              ),
            ),
          ],
        ),
      ),
    );
    await rig.drag(const Offset(200, 200), const Offset(60, 60));
    expect(rig.touches(), isEmpty);
    expect(rig.taps(), [_nowhere]);
  });

  testWidgets('the way over a text field is not kept, the tap is', (
    tester,
  ) async {
    await open(
      tester,
      const Scaffold(
        body: Center(
          child: TextField(
            obscureText: true,
            decoration: InputDecoration(labelText: 'PIN'),
          ),
        ),
      ),
    );
    await rig.drag(
      tester.getCenter(find.byType(TextField)),
      const Offset(120, 0),
    );
    expect(rig.touches(), isEmpty);
    expect(rig.taps().single['targetHint'], 'PIN');
    expect(rig.taps().single['xNorm'], closeTo(0.5, 0.01));
  });

  testWidgets('a dialog over a masked page keeps its own taps', (tester) async {
    await open(
      tester,
      const Scaffold(
        body: NabrilaMask(child: Center(child: Text('Account 4021'))),
      ),
    );
    showDialog<void>(
      context: tester.element(find.text('Account 4021')),
      builder: (_) => AlertDialog(
        content: TextButton(onPressed: () {}, child: const Text('Got it')),
      ),
    );
    await rig.play(600);
    await rig.drag(tester.getCenter(find.text('Got it')), const Offset(4, 0));
    expect(rig.taps().single['targetHint'], 'Got it');
    expect(rig.touches(), hasLength(1));

    rig.navigator().pop();
    await rig.play(600);
    await rig.drag(const Offset(300, 300), const Offset(4, 0));
    expect(rig.taps().last, _nowhere);
    expect(rig.touches(), hasLength(1));
  });

  testWidgets('a keypad of the app that lives over the pages', (tester) async {
    late OverlayEntry keypad;
    await open(tester, const Scaffold(body: Text('Your PIN')));
    rig.navigator().overlay!.insert(
      keypad = OverlayEntry(builder: (_) => Center(child: pad())),
    );
    await rig.play(100);
    final above =
        tester.getTopLeft(find.byKey(const Key('pad'))) + const Offset(82, -40);
    const into = Offset(0, 120);
    await rig.drag(above, into);
    expect(rig.touches(), isEmpty);

    rig.navigator().push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Receipt')),
      ),
    );
    await rig.play(1000);
    await rig.drag(above, into);
    expect(rig.touches(), isEmpty, reason: 'it stays over the next page');

    keypad.remove();
    await rig.play(100);
    await rig.drag(above, into);
    expect(rig.touches(), hasLength(1), reason: 'it is gone');
  });

  testWidgets('a mask nobody sees hides nothing else', (tester) async {
    final top = ScrollController();
    await open(
      tester,
      Scaffold(
        body: Column(
          children: [
            // On a tab that is not the one on view.
            SizedBox(
              height: 120,
              child: IndexedStack(
                sizing: StackFit.expand,
                children: [
                  TextButton(onPressed: () {}, child: const Text('Tab')),
                  const NabrilaMask(child: SizedBox.expand()),
                ],
              ),
            ),
            // Shrunk to nothing, as a card that has not opened yet.
            SizedBox(
              height: 40,
              child: Transform.scale(
                scale: 0,
                child: const NabrilaMask(child: SizedBox.expand()),
              ),
            ),
            SizedBox(
              height: 80,
              width: double.infinity,
              child: TextButton(onPressed: () {}, child: const Text('Bar')),
            ),
            // Half of it slid under the bar above.
            Expanded(
              child: ListView(
                controller: top,
                children: const [
                  NabrilaMask(child: SizedBox(height: 200)),
                  SizedBox(height: 2000),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    top.jumpTo(100);
    await rig.play(64);

    for (final label in ['Tab', 'Bar']) {
      await rig.drag(tester.getCenter(find.text(label)), const Offset(4, 0));
      expect(rig.taps().last['targetHint'], label);
    }
    expect(rig.touches(), hasLength(2));
    // What is left of the mask still is one.
    await rig.drag(const Offset(400, 290), const Offset(4, 0));
    expect(rig.taps().last, _nowhere);
    expect(rig.touches(), hasLength(2));
  });

  // A form that makes room for the keyboard scrolls once its frame is done.
  testWidgets('a page that scrolls right after it is painted', (tester) async {
    final album = _Album();
    final form = ScrollController();
    const secret = Color(0xFF00FF00);
    rig = ReplayRig(tester);
    await rig.open(
      Scaffold(
        body: SingleChildScrollView(
          controller: form,
          child: Column(
            children: [
              const SizedBox(height: 300),
              for (var i = 0; i < 12; i++)
                const NabrilaMask.solid(
                  child: Text(
                    '4111 1111',
                    style: TextStyle(fontSize: 40, color: secret, height: 2),
                  ),
                ),
              const SizedBox(height: 900),
            ],
          ),
        ),
      ),
      phone: album,
    );
    album.pictures.clear();
    for (var i = 1; i <= 60; i++) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => form.jumpTo((i % 10) * 37),
      );
      rig.recorder.interaction(tap: true);
      await rig.play(16);
    }
    expect(album.pictures, isNotEmpty);
    for (final picture in album.pictures) {
      var seen = 0;
      for (var at = 0; at < picture.length; at += 4) {
        final green = picture[at + 1] - math.max(picture[at], picture[at + 2]);
        if (green > 40) seen++;
      }
      expect(seen, 0);
    }
  });

  testWidgets('a mask that is gone hides nothing', (tester) async {
    final hidden = ValueNotifier(true);
    await open(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: hidden,
          builder: (_, on, _) => on
              ? const NabrilaMask(child: SizedBox.expand())
              : TextButton(onPressed: () {}, child: const Text('Home')),
        ),
      ),
    );
    await rig.drag(const Offset(200, 200), const Offset(4, 0));
    expect(rig.taps().last, _nowhere);
    hidden.value = false;
    await rig.play(48);
    await rig.drag(tester.getCenter(find.text('Home')), const Offset(4, 0));
    expect(rig.taps().last['targetHint'], 'Home');
    expect(rig.touches(), hasLength(1));
  });
}
