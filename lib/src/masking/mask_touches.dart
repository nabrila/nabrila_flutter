import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// The fingers on the app, and whether one of them may have lit something
/// inside a mask.
///
/// A mask hides what is written and leaves its background in view, and a key
/// that glows when it is pressed tells the digit as well as its number would.
/// So nothing is pictured of a mask while it may be lit: the replay waits
/// until the glow is gone, and a picture that cannot wait covers it whole.
class MaskTouches {
  MaskTouches(this._clock);

  final DateTime Function() _clock;

  /// What the slowest glow lasts once the finger left. `InkSparkle` takes
  /// 617 ms, and a ripple of Android itself up to 825.
  static const Duration glow = Duration(milliseconds: 900);

  /// Past this the pictures go on, with every mask covered whole: a finger
  /// that rests on one must not leave the report without a replay.
  static const Duration longestWait = Duration(seconds: 10);

  /// Past this, what opens was not opened by the last finger.
  static const Duration _justNow = Duration(seconds: 1);

  final Map<int, _Finger> _fingers = {};
  DateTime? _litSince;
  DateTime? _left;

  /// When a finger last came down or left, and whether it was on a mask.
  DateTime? _heard;
  bool _wasMasked = false;

  /// When something carried out of a mask was let go of.
  DateTime? _dropped;

  /// When the last finger left a mask, if any did.
  DateTime? get leftAt => _left;

  void down(PointerEvent event, {required bool masked}) {
    _heard = _clock();
    _fingers[event.pointer] = _Finger(event.position);
    _wasMasked = false;
    if (masked) reached(event.pointer);
  }

  /// The finger is on a mask now, wherever it came from.
  void reached(int pointer) {
    final finger = _fingers[pointer];
    if (finger == null || finger.masked) return;
    if (!lit) _litSince = _clock();
    finger.masked = true;
  }

  void move(PointerEvent event) {
    final finger = _fingers[event.pointer];
    if (finger == null || finger.far) return;
    finger.far = (event.position - finger.from).distance > kTouchSlop;
  }

  /// A list follows the finger that moved: what it touched was let go of, and
  /// that types nothing.
  void scrolled() {
    for (final finger in _fingers.values) {
      if (finger.far) finger.scrolls = true;
    }
  }

  void up(int pointer) {
    final finger = _fingers.remove(pointer);
    if (finger == null) return;
    _heard = _clock();
    _wasMasked = finger.masked;
    if (!finger.presses) return;
    _left = _heard;
    if (finger.far) _dropped = _heard;
  }

  /// Whether what opens now was opened from inside a mask. Null when no finger
  /// did it: a keyboard, a screen reader, or the app after a while.
  bool? get opens {
    if (_wasMasked || _fingers.values.any((finger) => finger.masked)) {
      return true;
    }
    final heard = _heard;
    if (_fingers.isNotEmpty) return false;
    return heard != null && _clock().difference(heard).abs() < _justNow
        ? false
        : null;
  }

  /// Whether a finger may be carrying something out of a mask: a card that is
  /// dragged, a row that changes place. It is drawn under the finger wherever
  /// it goes, and for a moment more once it is let go of.
  bool get carries {
    if (_fingers.values.any((finger) => finger.presses && finger.far)) {
      return true;
    }
    final dropped = _dropped;
    return dropped != null && _clock().difference(dropped).abs() < glow;
  }

  /// Whether a finger is down on something in a mask.
  bool get presses => _fingers.values.any((finger) => finger.presses);

  /// Whether a picture taken now has to cover every mask whole.
  bool get whole => lit || _pressedUnseen;

  /// Whether something that is not a finger may be pressing: a screen reader,
  /// a switch, a keyboard or a mouse. A key glows for them too, and nobody
  /// says when.
  static bool get _pressedUnseen {
    final platform = WidgetsBinding.instance.platformDispatcher;
    return platform.semanticsEnabled ||
        platform.accessibilityFeatures.accessibleNavigation ||
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
  }

  /// Whether something inside a mask may be lit right now.
  bool get lit {
    if (presses) return true;
    final left = _left;
    return left != null && _clock().difference(left).abs() < glow;
  }

  /// Whether it is worth waiting for it to go out.
  bool get waits {
    final since = _litSince;
    return lit &&
        since != null &&
        _clock().difference(since).abs() < longestWait;
  }
}

class _Finger {
  _Finger(this.from);

  final Offset from;
  bool masked = false;

  /// It moved enough to be dragging.
  bool far = false;
  bool scrolls = false;

  bool get presses => masked && !scrolls;
}
