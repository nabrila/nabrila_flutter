import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'masking/mask_zones.dart';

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
/// [NabrilaMask.solid] for hand-drawn content. A tap inside it carries neither
/// its place nor a `targetHint`, and a finger that touches it at any moment
/// leaves no path: where a finger goes on a PIN pad spells the PIN. The widget
/// paints normally the rest of the time.
///
/// A key that glows when it is pressed spells it too, so the replay waits for
/// it to go out and the screenshot covers the whole zone meanwhile. A control
/// whose color stays (the option that was picked) needs [NabrilaMask.solid].
///
/// What leaves the zone is covered on its way: the menu of a control in it, a
/// `Hero`, what a finger drags. A dialog, a sheet or a page that such a control
/// opens is a screen of its own and needs its own mask.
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

  @override
  SingleChildRenderObjectElement createElement() => _MaskElement(this);
}

/// Tells [MaskZones] while the mask is in the app's tree.
class _MaskElement extends SingleChildRenderObjectElement {
  _MaskElement(NabrilaMask super.widget);

  @override
  void mount(Element? parent, Object? newSlot) {
    super.mount(parent, newSlot);
    MaskZones.add(this);
  }

  @override
  void activate() {
    super.activate();
    MaskZones.add(this);
  }

  @override
  void deactivate() {
    MaskZones.remove(this);
    super.deactivate();
  }
}

/// The render object of [NabrilaMask]. It paints its child as usual: the
/// shapes that hide it are drawn over the picture after it is taken.
class RenderNabrilaMask extends RenderProxyBox {
  /// The same answer the child gives, but a touch that falls in a gap of what
  /// the mask wraps (between the keys of a pad) knows it went by here.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    final hit = hitTestChildren(result, position: position);
    result.add(BoxHitTestEntry(this, position));
    return hit;
  }
}
