import 'package:flutter/widgets.dart';

import '../design_widgets.dart';
import '../flow_tokens.g.dart';

/// What is painted behind [element], found by walking up its ancestors until
/// an opaque background shows up. Translucent ones are blended on top of it.
/// Null when nothing readable was found.
Color? surfaceBehind(Element element) {
  final layers = <Color>[];
  var opaque = false;
  element.visitAncestorElements((ancestor) {
    final color = backgroundOf(ancestor.widget);
    if (color != null && color.a > 0) {
      layers.add(color);
      if (color.a >= 1) {
        opaque = true;
        return false;
      }
    }
    return true;
  });
  if (!opaque) return null;
  return _blend(layers);
}

/// The surface that [widget] paints for what is under it, over [surface].
Color? surfaceAfter(Widget widget, Color? surface) {
  final color = backgroundOf(widget);
  if (color == null || color.a == 0) return surface;
  if (color.a >= 1) return color;
  return surface == null ? null : Color.alphaBlend(color, surface);
}

Color _blend(List<Color> layers) {
  var result = layers.last;
  for (var i = layers.length - 2; i >= 0; i--) {
    result = Color.alphaBlend(layers[i], result);
  }
  return result;
}

/// Color of the dots (or bars) that replace text drawn with [text] over
/// [surface]: the text's own color, opaque and softened 15% toward the
/// surface, so the line
/// looks like the text did. Never transparent.
Color barColor(Color? text, Color? surface) {
  final base = surface ?? _guessSurface(text);
  final ink = text ?? _guessInk(base);
  final opaque = Color.alphaBlend(ink, base);
  return Color.lerp(opaque, base, 0.15)!.withAlpha(0xFF);
}

Color _guessSurface(Color? text) =>
    text != null && text.computeLuminance() > 0.5
    ? FlowTokens.maskDarkSurface
    : FlowTokens.maskLightSurface;

Color _guessInk(Color surface) => surface.computeLuminance() > 0.5
    ? FlowTokens.maskInkOnLight
    : FlowTokens.maskInkOnDark;
