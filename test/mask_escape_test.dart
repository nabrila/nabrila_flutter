import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/capture.dart';

import 'support/replay_rig.dart';

// Flutter draws some of what is inside a mask in another place: the menu of a
// drop-down in a route of its own, a hero over both pages, a card under the
// finger that drags it. What is private there is a green picture.

const _green = Color(0xFF00FF00);

/// Keeps every picture as it is handed over, to look at it.
class _Album extends FakePhone {
  final List<Uint8List> pages = [];

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) {
    pages.add(Uint8List.fromList(rgba));
    return super.jpeg(rgba, width, height, quality: quality);
  }
}

int _greenIn(Uint8List rgba) {
  var seen = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 1] - rgba[i] > 40 && rgba[i + 1] - rgba[i + 2] > 40) seen++;
  }
  return seen;
}

/// Whether nothing at all can be made out.
bool _blank(Uint8List rgba) {
  final pixels = rgba.buffer.asUint32List();
  return pixels.every((pixel) => pixel == pixels.first);
}

void main() {
  late ReplayRig rig;
  late _Album album;
  late ui.Image secret;

  setUpAll(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(_green, BlendMode.src);
    secret = await recorder.endRecording().toImage(80, 30);
  });
  tearDown(() => Nabrila.debugSetRuntime(null));

  Widget card() => RawImage(image: secret, width: 80, height: 30);

  Widget option(int i) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [card(), Text('Account 40$i')],
  );

  Future<void> open(WidgetTester tester, Widget body) async {
    album = _Album();
    await (rig = ReplayRig(tester)).open(
      Scaffold(body: body),
      phone: album,
      platform: .android,
    );
    await rig.play(1500);
    album.pages.clear();
  }

  Element app(WidgetTester tester) => tester.element(
    find
        .descendant(
          of: find.byType(NabrilaScope),
          matching: find.byType(RepaintBoundary),
        )
        .first,
  );

  /// How much of the secret the screen shows, whatever the SDK does.
  Future<int> onScreen(WidgetTester tester) async {
    final boundary = app(tester).renderObject! as RenderRepaintBoundary;
    final seen = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = (await image.toByteData())!;
      image.dispose();
      return _greenIn(data.buffer.asUint8List());
    });
    return seen!;
  }

  /// How much of it the screenshot of a report shows, and whether that has
  /// nothing of the app at all.
  Future<({int green, bool blank})?> inScreenshot(WidgetTester tester) =>
      tester.runAsync(() async {
        ScreenCapture? shot;
        var done = false;
        unawaited(
          captureBoundary(
            app(tester).renderObject! as RenderRepaintBoundary,
            1,
            root: app(tester),
            touches: rig.runtime.touches,
          ).then((capture) {
            shot = capture;
            done = true;
          }),
        );
        while (!done) {
          await tester.pump(frame);
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final data = (await shot!.image.toByteData())!;
        shot!.dispose();
        final rgba = data.buffer.asUint8List();
        return (green: _greenIn(rgba), blank: _blank(rgba));
      });

  /// The secret is on the screen, and nothing of the SDK tells it. When no
  /// shape would cover it, the screenshot hides the [whole] screen.
  Future<void> expectHidden(WidgetTester tester, {bool whole = false}) async {
    expect(await onScreen(tester), greaterThan(0), reason: 'it is on view');
    expect(await inScreenshot(tester), (green: 0, blank: whole));
    expect(album.pages.map(_greenIn), everyElement(0));
    expect(album.pages.where(_blank), isEmpty, reason: 'the rest is seen');
    for (final tap in rig.taps()) {
      expect(tap['targetHint'], isNull);
      expect(tap['xNorm'], isNull);
    }
  }

  for (final (kind, mask) in [
    ('a mask', (Widget child) => NabrilaMask(child: child)),
    ('a solid mask', (Widget child) => NabrilaMask.solid(child: child)),
  ]) {
    group('out of $kind:', () {
      testWidgets('the menu of a drop-down', (tester) async {
        await open(
          tester,
          Center(
            child: mask(
              DropdownButton<int>(
                value: 1,
                onChanged: (_) {},
                items: [
                  for (final i in const [1, 2, 3])
                    DropdownMenuItem(value: i, child: option(i)),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byType(DropdownButton<int>));
        await rig.play(3000);
        await expectHidden(tester);
        expect(album.pages, isNotEmpty, reason: 'the replay goes on');
        await tester.tap(find.text('Account 402').last);
        await rig.play(2000);
        await expectHidden(tester);
      });

      testWidgets('the menu of a button, open for long', (tester) async {
        await open(
          tester,
          Center(
            child: mask(
              PopupMenuButton<int>(
                icon: card(),
                itemBuilder: (_) => [
                  for (final i in const [1, 2, 3])
                    PopupMenuItem(value: i, child: option(i)),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byType(PopupMenuButton<int>));
        await rig.play(12000);
        await expectHidden(tester);
        expect(album.pages, isNotEmpty, reason: 'the replay goes on');
      });

      testWidgets('the menu of a long press', (tester) async {
        await open(
          tester,
          Center(
            child: mask(
              SizedBox(
                width: 80,
                height: 30,
                child: Localizations(
                  locale: const Locale('en'),
                  delegates: const [
                    DefaultWidgetsLocalizations.delegate,
                    DefaultMaterialLocalizations.delegate,
                    DefaultCupertinoLocalizations.delegate,
                  ],
                  child: CupertinoContextMenu(
                    actions: const [
                      CupertinoContextMenuAction(child: Text('Copy')),
                    ],
                    child: card(),
                  ),
                ),
              ),
            ),
          ),
        );
        final finger = await tester.startGesture(
          tester.getCenter(find.byType(CupertinoContextMenu)),
        );
        await rig.play(1500);
        await finger.up();
        await rig.play(3000);
        await expectHidden(tester, whole: true);
        await tester.tapAt(const Offset(5, 5));
        await rig.play(2000);
        await expectHidden(tester);
        expect(album.pages, isNotEmpty, reason: 'the replay goes on after it');
      });

      testWidgets('a hero on its way', (tester) async {
        Widget page(double at) => Scaffold(
          body: Padding(
            padding: EdgeInsets.only(top: at, left: at / 2),
            child: mask(Hero(tag: 'card', child: card())),
          ),
        );
        await open(tester, page(20));
        rig.navigator().push(
          PageRouteBuilder<void>(
            transitionDuration: const Duration(seconds: 4),
            pageBuilder: (_, _, _) => page(400),
          ),
        );
        await rig.play(1500);
        await expectHidden(tester, whole: true);
        await rig.play(5000);
        await expectHidden(tester);
        expect(album.pages, isNotEmpty, reason: 'the replay goes on after it');
      });

      testWidgets('a card that is dragged', (tester) async {
        await open(
          tester,
          Center(
            child: mask(
              Draggable<int>(data: 1, feedback: card(), child: card()),
            ),
          ),
        );
        final finger = await tester.startGesture(
          tester.getCenter(find.byType(Draggable<int>)),
        );
        for (var i = 0; i < 20; i++) {
          await finger.moveBy(const Offset(0, 10));
          await rig.play(100);
        }
        await rig.play(12000);
        await expectHidden(tester, whole: true);
        await finger.up();
        await rig.play(2000);
        await expectHidden(tester);
      });

      testWidgets('a row that changes place', (tester) async {
        await open(
          tester,
          SizedBox(
            height: 200,
            child: mask(
              ReorderableListView(
                onReorderItem: (_, _) {},
                children: [
                  for (var i = 0; i < 4; i++)
                    SizedBox(key: ValueKey(i), height: 50, child: card()),
                ],
              ),
            ),
          ),
        );
        final finger = await tester.startGesture(const Offset(40, 25));
        await rig.play(700);
        for (var i = 0; i < 20; i++) {
          await finger.moveBy(const Offset(0, 12));
          await rig.play(100);
        }
        await rig.play(12000);
        await expectHidden(tester, whole: true);
        await finger.up();
        await rig.play(2000);
        await expectHidden(tester);
      });

      testWidgets('the list of a hand-made drop-down', (tester) async {
        final link = LayerLink();
        late OverlayEntry list;
        await open(
          tester,
          Center(
            child: mask(
              CompositedTransformTarget(
                link: link,
                child: Builder(
                  builder: (context) => GestureDetector(
                    key: const Key('opener'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Overlay.of(context).insert(
                      list = OverlayEntry(
                        builder: (_) => Positioned(
                          width: 320,
                          child: CompositedTransformFollower(
                            link: link,
                            offset: const Offset(0, 60),
                            child: Material(child: option(2)),
                          ),
                        ),
                      ),
                    ),
                    child: const SizedBox(width: 100, height: 50),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('opener')));
        await rig.play(3000);
        await tester.tapAt(
          tester.getCenter(find.byKey(const Key('opener'))) +
              const Offset(0, 50),
        );
        await rig.play(1500);
        await expectHidden(tester);
        list.remove();
        await rig.play(500);
      });

      testWidgets('the wheel of a picker', (tester) async {
        await open(
          tester,
          Center(
            child: SizedBox(
              height: 220,
              width: 200,
              child: mask(
                CupertinoPicker(
                  itemExtent: 32,
                  onSelectedItemChanged: (_) {},
                  children: [for (var i = 0; i < 9; i++) card()],
                ),
              ),
            ),
          ),
        );
        await rig.play(1500);
        await expectHidden(tester);
      });
    });
  }
}
