import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/capture.dart';

/// A picture as raw pixels.
class Shot {
  Shot(this.width, this.height, this.rgba);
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

Future<Shot> decodeShot(ui.Image image) async {
  final data = (await image.toByteData())!;
  return Shot(image.width, image.height, data);
}

Future<Shot> screenshot(WidgetTester tester, GlobalKey key) async {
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
    final shot = await decodeShot(capture.image);
    capture.dispose();
    return shot;
  }))!;
}
