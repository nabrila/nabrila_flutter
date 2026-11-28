import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// How a [NabrilaMask] looks in a screenshot and in the replay.
enum NabrilaMaskMode {
  /// Only what is private is replaced: each line of text by a row of dots on
  /// the surface behind it (an opaque bar when that surface is unknown) and
  /// each image by a plain placeholder. The card's background, border,
  /// shadow, dividers and icons stay. Anything inside that is not known to be
  /// safe (`CustomPaint`, `Texture`, platform views, unknown render objects)
  /// is covered whole.
  skeleton,

  /// The whole zone is one opaque block.
  solid,
}

/// Marks a zone of the screen that must never leave the phone.
///
/// In a screenshot and in the replay the private text and images inside it
/// are replaced by opaque shapes (see [NabrilaMaskMode.skeleton]); use
/// [NabrilaMask.solid] for hand-drawn content. Taps inside it never get a
/// `targetHint`. The widget paints normally the rest of the time.
///
/// It does not read text out of `CustomPaint` or images (those are covered
/// whole), and it cannot hide native views, which are marked instead.
class NabrilaMask extends SingleChildRenderObjectWidget {
  /// Hides the text and images inside [child], keeping the layout visible.
  const NabrilaMask({super.key, super.child}) : mode = NabrilaMaskMode.skeleton;

  /// Hides the whole zone behind one opaque block.
  const NabrilaMask.solid({super.key, super.child})
    : mode = NabrilaMaskMode.solid;

  /// What the capture paints over this zone.
  final NabrilaMaskMode mode;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderNabrilaMask();
}

/// The render object of [NabrilaMask]. It paints its child as usual: the
/// shapes that hide it are drawn over the picture after it is taken.
class RenderNabrilaMask extends RenderProxyBox {}
