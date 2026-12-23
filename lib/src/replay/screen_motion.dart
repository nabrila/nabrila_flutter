import 'package:flutter/widgets.dart';

import '../masking/text_shapes.dart' show placeIn;
import 'motion_series.dart';
import 'screen_place.dart';

/// One screen, sheet or dialog that came or went, and the screen below it:
/// only numbers, nothing of the app.
class ScreenTrack {
  ScreenTrack({required this.entering});

  bool entering;

  /// What moves, where it rests.
  List<int>? box;

  static const _tolerance = [5, 5, 2, 4];
  final MotionSeries top = MotionSeries(_tolerance);
  final MotionSeries below = MotionSeries(_tolerance);
  final MotionSeries dim = MotionSeries(const [4]);

  /// Whether nothing was seen to move. Some transitions draw a picture of the
  /// screen at another size and leave the screen itself where it was: saying
  /// it was still would be false, and the viewer fades what nobody measured.
  bool get still => top.still && below.still && dim.still;

  void close() {
    top.close();
    below.close();
    dim.close();
  }

  (Object?, int) pack(int zero) {
    final front = top.toJson(zero);
    final back = below.isEmpty ? const <int>[] : below.toJson(zero);
    final shade = dim.isEmpty ? const <int>[] : dim.toJson(zero);
    final json = {
      'way': entering ? 'in' : 'out',
      'box': box,
      'top': front,
      if (back.isNotEmpty) 'under': back,
      if (shade.isNotEmpty) 'dim': shade,
    };
    return (json, front.length + back.length + shade.length + 4);
  }
}

/// A change of screen while it happens: what ties its numbers to the app. Let
/// go as soon as it ends, so a page that closed does not stay in memory.
class _LiveScreen {
  _LiveScreen(this.over, this.under, this.startMs, {required bool entering})
    : track = ScreenTrack(entering: entering);

  /// The one on top: it comes in, or it leaves.
  final ModalRoute<dynamic> over;
  Route<dynamic>? under;
  final int startMs;
  final ScreenTrack track;
  RenderBox? _moving;

  /// Where it was last seen.
  List<int>? place;

  void sample(int t, RenderBox root) {
    var box = _moving;
    if (box == null || !box.attached) box = _moving = movingBoxOf(over);
    final at = box == null ? null : placeOf(box, root);
    if (box == null || at == null) return;
    track.top.look(t, at);
    place = [
      at[0],
      at[1],
      unitsOf(box.size.width, root.size.width),
      unitsOf(box.size.height, root.size.height),
    ];
    if (!over.opaque) track.dim.look(t, [barrierOf(over)]);
    final behind = under;
    if (behind is! ModalRoute) return;
    final page = behind.subtreeContext?.findRenderObject();
    final below = page is RenderBox ? placeOf(page, root) : null;
    if (below != null) track.below.look(t, below);
  }
}

/// How screens, sheets and dialogs come and go.
class ScreenMotion {
  _LiveScreen? _live;

  /// Oldest first.
  final List<ScreenTrack> tracks = [];

  /// Where each screen rested as it came in, and on a screen of which size.
  final Expando<(List<int>, Size)> _rest = Expando('nabrila-rest');

  /// Screens that never stopped moving, not to be followed again until they
  /// do.
  final Expando<bool> _endless = Expando('nabrila-endless');

  /// The routes on view, for the back gesture: it moves a screen before any
  /// route changes.
  Iterable<Route<dynamic>> Function() tops = () => const [];

  static const int _mostTracks = 100;

  /// Longest a screen may take to come or go and still hold the pictures
  /// back: past it (an endless animation) they are taken again.
  static const int _holdMs = 1500;

  /// Past this, it is let go.
  static const int _longestMs = 4000;

  bool moving(int now) {
    final live = _live;
    return live != null && now - live.startMs < _holdMs;
  }

  /// The route on view changed from [was] to [now]. When one of them slides,
  /// fades or grows, it is measured until it stops.
  void changed(Route<dynamic> was, Route<dynamic> now, int t, RenderBox root) {
    // The first frame of a page may be laid out offstage (to place its
    // heroes), with its animation shown as already complete.
    final entering =
        now is ModalRoute &&
        (now.offstage || now.animation?.status == AnimationStatus.forward);
    if (entering) {
      _start(now, was, t, root, entering: true);
    } else if (was is ModalRoute &&
        was.animation?.status == AnimationStatus.reverse) {
      final live = _live;
      if (live != null && identical(live.over, was)) {
        // It was on its way in, or the back gesture was already moving it.
        live.under = now;
        live.track.entering = false;
        live.track.box ??= _restOf(was, root);
      } else {
        _start(was, now, t, root, entering: false);
      }
    } else {
      _end(root);
    }
  }

  /// Right after a frame is painted: the boxes are where the person sees
  /// them. True when a screen just came to rest.
  bool onFrame(int now, RenderBox root) {
    if (_live == null) _findGesture(now, root);
    final live = _live;
    if (live == null || live.over.offstage) return false;
    final over = live.over;
    final page = over.subtreeContext;
    // A tab nobody sees any more stops half way.
    if (page != null && !TickerMode.getValuesNotifier(page).value.enabled) {
      drop();
      return false;
    }
    live.sample(now, root);
    final status = over.animation?.status;
    final gone = !(page?.mounted ?? false);
    if (status == AnimationStatus.completed) {
      // A back gesture let go half way leaves everything as it was.
      if (!live.track.entering) {
        drop();
      } else {
        live.track.box = live.place;
        if (live.place case final box?) _rest[over] = (box, root.size);
        _end(root);
      }
      return true;
    }
    if (gone || status == null || status == AnimationStatus.dismissed) {
      _end(root);
      return true;
    }
    if (now - live.startMs > _longestMs) {
      _endless[over] = true;
      drop();
    }
    return false;
  }

  /// What was moving is not worth keeping: its tab is not on view any more,
  /// or nobody is measuring.
  void drop() => _live = null;

  void _start(
    ModalRoute<dynamic> over,
    Route<dynamic>? under,
    int now,
    RenderBox root, {
    required bool entering,
  }) {
    _end(root);
    final live = _live = _LiveScreen(over, under, now, entering: entering);
    // One that enters is measured from its next frame: this one may have been
    // laid out offstage, already in its place.
    if (entering) return;
    live.sample(now, root);
    // Of a sheet nobody saw come in, the first look is the best there is.
    live.track.box = _restOf(over, root) ?? live.place;
  }

  void _end(RenderBox root) {
    final live = _live;
    _live = null;
    if (live == null || live.under == null) return;
    final track = live.track..close();
    if (track.top.isEmpty || track.still) return;
    // Another screen came before this one got to its place.
    track.box ??= _restOf(live.over, root) ?? live.place;
    tracks.add(track);
    if (tracks.length > _mostTracks) tracks.removeAt(0);
  }

  /// Where [route] stays when nothing moves it, if anybody knows: a page
  /// fills its navigator.
  List<int>? _restOf(ModalRoute<dynamic> route, RenderBox root) {
    if (_rest[route] case (final box, final size) when size == root.size) {
      return box;
    }
    if (!route.opaque) return null;
    final all = route.navigator?.overlay?.context.findRenderObject();
    final rect = all is RenderBox ? placeIn(all, root) : null;
    return rect == null ? null : boxUnits(rect, root.size);
  }

  /// A finger pulling a screen back from the edge, or a sheet down.
  void _findGesture(int now, RenderBox root) {
    for (final route in tops()) {
      if (route is! ModalRoute) continue;
      final animation = route.animation;
      if (animation == null || animation.isCompleted) {
        _endless[route] = null;
        continue;
      }
      if (animation.isDismissed || _endless[route] == true) continue;
      return _start(route, null, now, root, entering: false);
    }
  }
}
