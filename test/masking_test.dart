import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/capture.dart';
import 'package:nabrila/src/masking/surface.dart';
import 'package:nabrila/src/replay/replay_masks.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';

const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);
const _white = Color(0xFFFFFFFF);

/// A picture as raw pixels.
class _Shot {
  _Shot(this.width, this.height, this.rgba);
  final int width;
  final int height;
  final ByteData rgba;

  List<int> at(int x, int y) {
    final i = (y * width + x) * 4;
    return [
      rgba.getUint8(i),
      rgba.getUint8(i + 1),
      rgba.getUint8(i + 2),
      rgba.getUint8(i + 3),
    ];
  }

  /// Pixels within [tol] of [color] on every channel, and their box.
  ({int count, Rect box}) find(Color color, {int tol = 20}) {
    final want = [color.r, color.g, color.b].map((c) => (c * 255).round());
    final w = want.toList();
    var count = 0;
    var box = Rect.zero;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final p = at(x, y);
        if ((p[0] - w[0]).abs() <= tol &&
            (p[1] - w[1]).abs() <= tol &&
            (p[2] - w[2]).abs() <= tol) {
          final r = Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1);
          box = count == 0 ? r : box.expandToInclude(r);
          count++;
        }
      }
    }
    return (count: count, box: box);
  }
}

Future<_Shot> _decode(ui.Image image) async {
  final data = (await image.toByteData())!;
  return _Shot(image.width, image.height, data);
}

Future<_Shot> _screenshot(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final capturing = captureBoundary(
      boundary,
      1,
      root: key.currentContext! as Element,
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final capture = (await capturing)!;
    final shot = await _decode(capture.image);
    capture.dispose();
    return shot;
  }))!;
}

Future<_Shot> _replay(WidgetTester tester, GlobalKey key) async {
  final recorder = ReplayRecorder(options: const NabrilaReplay(maxSide: 4000));
  return (await tester.runAsync(() async {
    await recorder.debugCaptureNow(() => key.currentContext);
    final codec = await ui.instantiateImageCodec(recorder.frames.single.bytes);
    final image = (await codec.getNextFrame()).image;
    final shot = await _decode(image);
    image.dispose();
    return shot;
  }))!;
}

/// The same scene through the screenshot and through the replay.
Future<Map<String, _Shot>> _both(WidgetTester tester, GlobalKey key) async => {
  'screenshot': await _screenshot(tester, key),
  'replay': await _replay(tester, key),
};

Widget _scene(GlobalKey key, Widget child) => RepaintBoundary(
  key: key,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      backgroundColor: _white,
      body: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

Widget _field(
  TextEditingController controller, {
  bool obscure = false,
  double size = 14,
  int? maxLines = 1,
  double width = 200,
  ScrollController? scroll,
}) => SizedBox(
  width: width,
  height: maxLines == 1 ? size * 2 : size * 3,
  child: EditableText(
    controller: controller,
    focusNode: FocusNode(),
    scrollController: scroll,
    obscureText: obscure,
    maxLines: maxLines,
    style: TextStyle(fontSize: size, color: _green),
    cursorColor: _blue,
    backgroundCursorColor: _blue,
  ),
);

/// Separate stretches of [color] along row [y] of [shot], between [left] and
/// [right]: one for a bar, one per dot for a line of dots.
int _runs(_Shot shot, Color color, int y, int left, int right) {
  final want = [
    color.r,
    color.g,
    color.b,
  ].map((c) => (c * 255).round()).toList();
  var runs = 0;
  var inside = false;
  for (var x = left; x <= right; x++) {
    final p = shot.at(x, y);
    final hit = List.generate(
      3,
      (i) => (p[i] - want[i]).abs() <= 3,
    ).every((ok) => ok);
    if (hit && !inside) runs++;
    inside = hit;
  }
  return runs;
}

void main() {
  testWidgets(
    'text field: value hidden, label kept, in screenshot and replay',
    (tester) async {
      final key = GlobalKey();
      final controller = TextEditingController(text: 'ana@x.co');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _scene(
          key,
          SizedBox(
            width: 200,
            child: TextField(
              controller: controller,
              style: const TextStyle(color: _green, fontSize: 14),
              decoration: const InputDecoration(
                labelText: 'Email',
                labelStyle: TextStyle(color: _blue),
                floatingLabelStyle: TextStyle(color: _blue),
              ),
            ),
          ),
        ),
      );
      final fieldBox = tester.getRect(find.byType(EditableText));

      for (final MapEntry(key: name, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        expect(shot.find(_green).count, 0, reason: '$name: no green left');
        expect(shot.find(_blue).count, greaterThan(20), reason: '$name: label');
        // The bar: the text's color softened toward the white surface.
        final bar = shot.find(const Color(0xFF26FF26), tol: 3);
        expect(bar.count, greaterThan(100), reason: '$name: bar exists');
        expect(bar.box.width, lessThan(fieldBox.width), reason: name);
        expect(bar.box.width, lessThan(controller.text.length * 14.0 + 12));
        // The bar sits where the text was.
        expect(bar.box.center.dy, closeTo(fieldBox.center.dy, 10));
      }
    },
  );

  testWidgets('over a known surface the text becomes dots on that surface', (
    tester,
  ) async {
    final key = GlobalKey();
    final controller = TextEditingController(text: 'ana@example.com');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _scene(key, _field(controller, size: 20, width: 500)),
    );
    final fieldBox = tester.getRect(find.byType(EditableText));
    for (final MapEntry(key: name, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: '$name: no letter left');
      final dots = shot.find(const Color(0xFF26FF26), tol: 3);
      expect(dots.count, greaterThan(20), reason: '$name: dots exist');
      expect(dots.box.width, lessThan(fieldBox.width), reason: name);
      final row = dots.box.center.dy.round();
      final runs = _runs(
        shot,
        const Color(0xFF26FF26),
        row,
        dots.box.left.floor(),
        dots.box.right.ceil(),
      );
      // Several separate dots, with the white surface showing between them.
      expect(runs, greaterThanOrEqualTo(5), reason: '$name: dots, not a bar');
      expect(shot.at(fieldBox.right.round() - 2, row), [255, 255, 255, 255]);
    }
  });

  testWidgets('over a surface it cannot read the text stays a solid bar', (
    tester,
  ) async {
    final key = GlobalKey();
    final controller = TextEditingController(text: 'ana@example.com');
    addTearDown(controller.dispose);
    // No Scaffold and no colored ancestor: nothing says what is behind.
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Align(
            alignment: Alignment.topLeft,
            child: _field(controller, size: 20, width: 500),
          ),
        ),
      ),
    );
    final shot = await _screenshot(tester, key);
    expect(shot.find(_green).count, 0);
    // With no surface to go by, light text is taken to sit on a dark one.
    final color = barColor(_green, null);
    final bar = shot.find(color, tol: 3);
    expect(bar.count, greaterThan(100));
    expect(bar.box.width, lessThan(500));
    final runs = _runs(
      shot,
      color,
      bar.box.center.dy.round(),
      bar.box.left.ceil(),
      bar.box.right.floor(),
    );
    expect(runs, 1);
  });

  testWidgets('obscured field: the bar has the same width at any length', (
    tester,
  ) async {
    final widths = <String, List<double>>{};
    for (final length in [3, 20]) {
      final key = GlobalKey();
      final controller = TextEditingController(text: 'x' * length);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _scene(key, _field(controller, obscure: true, size: 3)),
      );
      for (final MapEntry(key: name, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        expect(shot.find(_green).count, 0, reason: '$name $length');
        final bar = shot.find(const Color(0xFF26FF26), tol: 3);
        expect(bar.count, greaterThan(0), reason: '$name $length');
        (widths[name] ??= []).add(bar.box.width);
      }
    }
    for (final w in widths.values) {
      expect(w[0], w[1]);
      expect(w[0], greaterThanOrEqualTo(72));
      expect(w[0], lessThan(80));
    }
  });

  testWidgets('obscured field: a short and a long password get the same bar', (
    tester,
  ) async {
    // At 14 pt three characters are narrower than the bar and forty are
    // wider: the width must never follow the text.
    final widths = <String, List<double>>{};
    for (final length in [3, 40]) {
      final key = GlobalKey();
      final controller = TextEditingController(text: 'x' * length);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_scene(key, _field(controller, obscure: true)));
      for (final MapEntry(key: name, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        final bar = shot.find(const Color(0xFF26FF26), tol: 3);
        expect(bar.count, greaterThan(0), reason: '$name $length');
        (widths[name] ??= []).add(bar.box.width);
      }
    }
    for (final w in widths.values) {
      expect(w[0], w[1]);
      expect(w[0], greaterThanOrEqualTo(64));
      expect(w[0], lessThan(84));
    }
  });

  testWidgets('a long obscured value is covered wherever it shows', (
    tester,
  ) async {
    final key = GlobalKey();
    final controller = TextEditingController(text: 'x' * 40);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_scene(key, _field(controller, obscure: true)));
    for (final shot in (await _both(tester, key)).values) {
      expect(shot.find(_green).count, 0);
    }
  });

  testWidgets('an empty field draws nothing', (tester) async {
    final key = GlobalKey();
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(_scene(key, _field(controller)));
    final element = key.currentContext! as Element;
    final box = element.findRenderObject()! as RenderBox;
    expect(scanMasks(element, box).shapes, isEmpty);
  });

  testWidgets('multiline and scrolled fields leave no green', (tester) async {
    final key = GlobalKey();
    final multi = TextEditingController(
      text: List.filled(8, 'secret').join('\n'),
    );
    final single = TextEditingController(text: 'secret ' * 20);
    final multiScroll = ScrollController();
    final singleScroll = ScrollController();
    addTearDown(() {
      multi.dispose();
      single.dispose();
      multiScroll.dispose();
      singleScroll.dispose();
    });
    await tester.pumpWidget(
      _scene(
        key,
        Column(
          children: [
            _field(multi, maxLines: 3, scroll: multiScroll),
            const SizedBox(height: 20),
            _field(single, scroll: singleScroll),
          ],
        ),
      ),
    );
    multiScroll.jumpTo(multiScroll.position.maxScrollExtent / 2);
    singleScroll.jumpTo(singleScroll.position.maxScrollExtent);
    await tester.pump();
    expect(multiScroll.offset, greaterThan(0));
    expect(singleScroll.offset, greaterThan(0));
    for (final MapEntry(key: name, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: name);
      expect(shot.find(const Color(0xFF26FF26), tol: 3).count, greaterThan(0));
    }
  });

  testWidgets('a masked card keeps its background and loses its text', (
    tester,
  ) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      _scene(
        key,
        const NabrilaMask(
          child: Card(
            margin: EdgeInsets.all(10),
            child: ColoredBox(
              color: _blue,
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '4242 4242',
                      style: TextStyle(color: _green, fontSize: 14),
                    ),
                    Text(
                      'Ana Quispe',
                      style: TextStyle(color: _green, fontSize: 14),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final card = tester.getRect(find.byType(ColoredBox).last);
    for (final MapEntry(key: name, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: '$name: no green');
      // Still blue where there is no text: the card's corner and its middle
      // gap between the two lines.
      final corner = shot.at(card.left.round() + 2, card.top.round() + 2);
      expect(corner, [0, 0, 255, 255], reason: '$name: background stays');
      expect(shot.find(_blue, tol: 0).count, greaterThan(500), reason: name);
      // A bar covers each text line; the second line is not left in the clear.
      final lines = tester.getRect(find.text('Ana Quispe'));
      final inside = shot.at(lines.center.dx.round(), lines.center.dy.round());
      expect(inside, isNot([0, 0, 255, 255]), reason: '$name: text covered');
    }
  });

  testWidgets('what hangs out of a mask is covered too, and only that', (
    tester,
  ) async {
    const secret = ColoredBox(color: _green);
    for (final (name, mask) in [
      ('solid', NabrilaMask.solid.call),
      ('skeleton', NabrilaMask.new),
    ]) {
      final key = GlobalKey();
      await tester.pumpWidget(
        _scene(
          key,
          Padding(
            padding: const EdgeInsets.all(80),
            child: mask(
              child: SizedBox(
                width: 100,
                height: 100,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // A badge on the corner, and a card moved out of its place.
                    const Positioned(
                      left: 90,
                      top: -30,
                      width: 40,
                      height: 20,
                      child: Text(
                        '4242',
                        style: TextStyle(color: _green, fontSize: 16),
                      ),
                    ),
                    if (name == 'solid')
                      Positioned(
                        left: 0,
                        top: 60,
                        width: 40,
                        height: 20,
                        child: Transform.translate(
                          offset: const Offset(0, 70),
                          child: secret,
                        ),
                      ),
                    // A list keeps rows below its end that nobody sees.
                    Positioned.fill(
                      top: 50,
                      child: ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          for (var i = 0; i < 20; i++)
                            const SizedBox(height: 30, child: Text('row')),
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
      for (final MapEntry(key: where, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        expect(shot.find(_green).count, 0, reason: '$name $where');
        // Right below the mask, where the rows nobody sees would be.
        expect(shot.at(150, 195), [255, 255, 255, 255], reason: '$name $where');
      }
    }
  });

  testWidgets('a covered row that goes under the bar is cut by it', (
    tester,
  ) async {
    for (final (name, mask) in [
      ('solid', NabrilaMask.solid.call),
      ('skeleton', NabrilaMask.new),
    ]) {
      final key = GlobalKey();
      final list = ScrollController(initialScrollOffset: 30);
      addTearDown(list.dispose);
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              backgroundColor: _white,
              appBar: AppBar(backgroundColor: _blue, toolbarHeight: 60),
              body: ListView(
                controller: list,
                children: [
                  for (var i = 0; i < 40; i++)
                    mask(
                      child: const SizedBox(
                        height: 50,
                        child: Text(
                          'secret',
                          style: TextStyle(color: _green, fontSize: 40),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      for (final MapEntry(key: where, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        expect(shot.find(_green).count, 0, reason: '$name $where');
        for (var y = 2; y < 58; y += 4) {
          final px = shot.at(20, y);
          expect(px[2] - px[0], greaterThan(200), reason: '\$name \$where \$y');
        }
      }
    }
  });

  testWidgets('a menu over the bar is not cut by the list its button is in', (
    tester,
  ) async {
    final key = GlobalKey();
    final menu = OverlayPortalController();
    final list = ScrollController(initialScrollOffset: 30);
    addTearDown(list.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: _white,
            appBar: AppBar(backgroundColor: _blue, toolbarHeight: 60),
            body: ListView(
              controller: list,
              children: [
                OverlayPortal(
                  controller: menu,
                  overlayChildBuilder: (_) => const Positioned(
                    left: 10,
                    top: 5,
                    child: NabrilaMask(
                      child: Text(
                        'secret',
                        style: TextStyle(color: _green, fontSize: 30),
                      ),
                    ),
                  ),
                  child: const SizedBox(height: 50),
                ),
                const SizedBox(height: 3000),
              ],
            ),
          ),
        ),
      ),
    );
    menu.show();
    await tester.pump();
    expect(find.text('secret'), findsOneWidget);
    for (final MapEntry(key: where, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: where);
    }
  });

  testWidgets('nothing is cut under a header one can see through', (
    tester,
  ) async {
    final key = GlobalKey();
    final list = ScrollController(initialScrollOffset: 30);
    addTearDown(list.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: _white,
            body: CustomScrollView(
              controller: list,
              slivers: [
                const SliverAppBar(
                  pinned: true,
                  toolbarHeight: 60,
                  backgroundColor: Color(0x00000000),
                  elevation: 0,
                  scrolledUnderElevation: 0,
                ),
                SliverList.builder(
                  itemCount: 40,
                  itemBuilder: (_, _) => const NabrilaMask(
                    child: SizedBox(
                      height: 50,
                      child: Text(
                        'secret',
                        style: TextStyle(color: _green, fontSize: 40),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    for (final MapEntry(key: where, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: where);
    }
  });

  testWidgets('text that is let out of its box', (tester) async {
    const wide = SizedBox(
      width: 60,
      height: 20,
      child: Text(
        '4021 3344 9000',
        softWrap: false,
        overflow: TextOverflow.visible,
        style: TextStyle(fontSize: 20, color: _green),
      ),
    );
    const tall = SizedBox(
      width: 60,
      height: 20,
      child: Text(
        '4021 3344 9000',
        overflow: TextOverflow.visible,
        style: TextStyle(fontSize: 20, color: _green),
      ),
    );
    for (final text in const [wide, tall]) {
      final key = GlobalKey();
      await tester.pumpWidget(_scene(key, NabrilaMask.solid(child: text)));
      for (final MapEntry(key: where, value: shot) in (await _both(
        tester,
        key,
      )).entries) {
        expect(shot.find(_green).count, 0, reason: where);
      }

      // Its dots take the color of the text, so here they are measured.
      await tester.pumpWidget(_scene(key, NabrilaMask(child: text)));
      final written = tester.renderObject<RenderParagraph>(
        find.byType(RichText),
      );
      final dots =
          scanMasks(
                key.currentContext! as Element,
                key.currentContext!.findRenderObject()! as RenderBox,
              ).shapes
              .map((shape) => shape.rect)
              .reduce((a, b) => a.expandToInclude(b));
      expect(dots.width, greaterThanOrEqualTo(written.textSize.width));
      expect(dots.height, greaterThanOrEqualTo(written.textSize.height));
    }
  });

  // The boxes say where things are laid out. These paint them somewhere else,
  // so no picture is taken meanwhile.
  testWidgets('what is private and painted away from its box', (tester) async {
    final key = GlobalKey();
    final value = TextEditingController(text: '4111 1111');
    Future<bool> frozen(Widget child) async {
      await tester.pumpWidget(_scene(key, child));
      return scanMasks(
        key.currentContext! as Element,
        key.currentContext!.findRenderObject()! as RenderBox,
      ).frozen;
    }

    const card = NabrilaMask(child: Text('4111'));
    Widget pulled(double strength, Widget child) => StretchEffect(
      stretchStrength: strength,
      axis: Axis.vertical,
      child: child,
    );
    expect(await frozen(pulled(0.3, card)), isTrue);
    expect(await frozen(pulled(0, card)), isFalse, reason: 'at rest');
    expect(await frozen(pulled(0.3, const Text('Menu'))), isFalse);

    Widget glass(Widget child) => Stack(
      children: [
        child,
        const RawMagnifier(size: Size(80, 40), magnificationScale: 2),
      ],
    );
    expect(await frozen(glass(_field(value))), isTrue);
    expect(await frozen(glass(const Text('Menu'))), isFalse);
  });

  testWidgets('CustomPaint and solid masks are covered whole', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      _scene(
        key,
        Row(
          children: [
            NabrilaMask(
              child: SizedBox(
                width: 100,
                height: 100,
                child: CustomPaint(painter: _GreenPainter()),
              ),
            ),
            const SizedBox(width: 20),
            const NabrilaMask.solid(
              child: SizedBox(
                width: 100,
                height: 100,
                child: Card(color: _green, child: Text('4242')),
              ),
            ),
          ],
        ),
      ),
    );
    final first = tester.getRect(find.byType(CustomPaint).last);
    final second = tester.getRect(find.byType(Card));
    for (final MapEntry(key: name, value: shot) in (await _both(
      tester,
      key,
    )).entries) {
      expect(shot.find(_green).count, 0, reason: name);
      for (final r in [first, second]) {
        for (final p in [r.topLeft, r.bottomRight, r.center]) {
          final px = shot.at(
            p.dx.round().clamp(0, shot.width - 1) -
                (p == r.bottomRight ? 1 : 0),
            p.dy.round().clamp(0, shot.height - 1) -
                (p == r.bottomRight ? 1 : 0),
          );
          expect(px, [0xE5, 0xE7, 0xEB, 255], reason: '$name $p');
        }
      }
    }
  });
}

class _GreenPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawRect(Offset.zero & size, Paint()..color = _green);

  @override
  bool shouldRepaint(_GreenPainter oldDelegate) => false;
}
