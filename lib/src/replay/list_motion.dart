import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../mask.dart';
import '../masking/mask_routes.dart';
import 'list_mark.dart';
import 'motion_series.dart';
import 'screen_place.dart';

/// How far a list scrolled, from the moment it started until it came to rest:
/// only numbers, nothing of the app.
class ListTrack {
  ListTrack({
    required this.id,
    required this.around,
    required this.box,
    required this.vertical,
  });

  /// The same list keeps its number from one gesture to the next.
  final int id;

  /// The lists it is in, closest first: it goes along when they scroll.
  final List<int> around;

  /// The part of it on view at the first point of [offset]. A viewer that knows
  /// where the lists around it were by then knows where it is ever after.
  final List<int> box;

  /// The way it goes on the screen, whatever the app did to turn it.
  final bool vertical;
  final MotionSeries offset = MotionSeries(const [4]);

  int get extent => vertical ? box[3] : box[2];

  /// [moved] are the lists the report tells about: of the ones around it, the
  /// closest of those carries it.
  (Object?, int) pack(int zero, Set<int> moved) {
    final points = offset.toJson(zero);
    final json = {
      'id': id,
      'in': ?around.where(moved.contains).firstOrNull,
      'axis': vertical ? 'y' : 'x',
      'box': box,
      'points': points,
    };
    return (json, points.length + 5);
  }
}

/// A list while it moves: what ties its numbers to the app. Let go as soon
/// as it rests, so nothing of a page that closed stays in memory.
class _LiveList {
  _LiveList({
    required this.track,
    required this.mark,
    required this.list,
    required this.box,
    required this.boxMs,
    required this.ticking,
    required this.pull,
    required this.screen,
  }) : size = box.size;

  final ListTrack track;
  final ListMark mark;
  final ScrollableState list;
  final RenderBox box;

  /// The instant the box of [track] is of.
  final int boxMs;

  /// Off while a page covers the list or its tab is not the one on view.
  final ValueListenable<TickerModeData> ticking;

  /// Pixels of the screen the content goes up (or left) for each pixel the
  /// list scrolls: one, unless the app draws it larger, or turned around.
  final double pull;
  final Size screen;
  final Size size;

  /// Offset at the last picture.
  int? pictured;

  /// When it stopped. It is held a moment longer: a list that moves by jumps
  /// (a strip of news) is one movement, not hundreds.
  int? stoppedMs;

  /// Under a finger, or flying: a jump never does.
  bool ran = false;

  bool get runs => list.position.isScrollingNotifier.value;

  /// Whether it is still there, on view, on a screen of the same size.
  bool shows(RenderBox root) =>
      box.attached &&
      box.hasSize &&
      root.size == screen &&
      ticking.value.enabled;

  bool restedFor(int ms, int now) => switch (stoppedMs) {
    final since? => now - since > ms,
    null => false,
  };

  /// The first point: where it was before it [moved], when its box was read. In
  /// a page that flies, one frame later the box is somewhere else.
  void begin({double moved = 0}) {
    if (!track.offset.isEmpty || !list.position.hasPixels) return;
    mark.begin(list.position.pixels);
    sample(boxMs, minus: moved);
  }

  /// It says that it went this far.
  void scrolled(double by) {
    track.offset.isEmpty ? begin(moved: by) : mark.scrolled(by);
  }

  void sample(int t, {double minus = 0}) {
    if (!list.position.hasPixels) return;
    final seen = (mark.read(list.position, box) - minus) * pull;
    if (!seen.isFinite) return;
    final units = unitsOf(seen, track.vertical ? screen.height : screen.width);
    pictured ??= units;
    track.offset.look(t, [units]);
  }
}

/// The lists of the app, told by what each scrollable says on its way up.
/// Nothing of one inside a [NabrilaMask] or a text field: a wheel spells a
/// PIN as well as a pad.
class ListMotion {
  /// By the context each one speaks from; null for one that is not measured.
  final Map<BuildContext, _LiveList?> _live = {};
  final Expando<ListMark> _marks = Expando('nabrila-scroll');
  int _nextId = 1;

  /// Oldest first.
  final List<ListTrack> tracks = [];

  static const int _mostTracks = 200;
  static const int _mostPoints = 600;

  /// How long a list may rest and still go on with the same movement, and
  /// the least a track lasts when the list changes size as it moves.
  static const int _pauseMs = 250;

  /// Whether a finger or its own inertia is moving a list.
  bool get running => _live.values.any((list) => list?.ran ?? false);

  /// How much of its own box the most scrolled list moved since the last
  /// picture: past one, content went by that no picture has.
  double get travelled {
    var most = 0.0;
    for (final list in _live.values) {
      final from = list?.pictured;
      if (list == null || from == null) continue;
      final part = (list.track.offset.last(0) - from).abs() / list.track.extent;
      if (part > most) most = part;
    }
    return most;
  }

  /// A picture was just taken: distances count from here.
  void pictured() {
    for (final list in _live.values) {
      if (list != null && !list.track.offset.isEmpty) {
        list.pictured = list.track.offset.last(0);
      }
    }
  }

  /// [laidOutMs] is the instant the boxes of the app are of.
  void onScroll(
    ScrollNotification notification,
    int now,
    RenderBox root, {
    required int laidOutMs,
  }) {
    final context = notification.context;
    if (context == null) return;
    if (notification is ScrollStartNotification) {
      _start(context, now, root, laidOutMs: laidOutMs);
    } else if (notification is ScrollUpdateNotification) {
      if (!_live.containsKey(context)) {
        _start(context, now, root, laidOutMs: laidOutMs);
      }
      // A jump says that it starts once it is over: only this tells from where.
      _live[context]?.scrolled(notification.scrollDelta ?? 0);
    } else if (notification is ScrollEndNotification) {
      final list = _live[context];
      if (list == null) {
        _live.remove(context);
      } else {
        // What was just painted does not show it yet.
        list
          ..begin()
          ..sample(math.max(now, list.boxMs + 1))
          ..stoppedMs = now;
      }
    }
  }

  /// Right after a frame is painted. True when a list just came to rest.
  bool onFrame(int now, RenderBox root) {
    if (_live.isEmpty) return false;
    var stopped = false;
    for (final MapEntry(key: context, value: list) in _live.entries.toList()) {
      if (list == null) {
        if (!context.mounted) _live.remove(context);
        continue;
      }
      if (!list.shows(root)) {
        stopped = stopped || list.ran;
        _close(context);
        continue;
      }
      if (list.stoppedMs == null) {
        list
          ..begin()
          ..sample(now);
      }
      final runs = list.runs;
      // An app that keeps the end of a scroll to itself is heard anyway.
      if (runs) {
        list.stoppedMs = null;
      } else {
        list.stoppedMs ??= now;
      }
      stopped = stopped || (list.ran && !runs);
      list.ran = runs;
      if (list.restedFor(_pauseMs, now)) {
        _close(context);
      } else {
        _renew(context, list, now, root);
      }
    }
    return stopped;
  }

  void rest() => _live.keys.toList().forEach(_close);

  void _close(BuildContext context) => _live.remove(context)
    ?..track.offset.close()
    ..mark.rest();

  ListMark _markOf(ScrollableState list) =>
      _marks[list] ??= ListMark(_nextId++);

  void _start(
    BuildContext context,
    int now,
    RenderBox root, {
    required int laidOutMs,
  }) {
    // While no frame is measured nobody else lets go of the lists that are
    // gone.
    for (final other in _live.keys.toList()) {
      if (!other.mounted) _close(other);
    }
    final known = _live[context];
    if (known != null && known.shows(root) && !known.restedFor(_pauseMs, now)) {
      known.stoppedMs = null;
      return;
    }
    _close(context);
    _live[context] = _open(context, root, laidOutMs);
  }

  /// Goes on in a new track once the one it has is full, or once the list is
  /// another size (a header that folds as it scrolls).
  void _renew(BuildContext context, _LiveList list, int now, RenderBox root) {
    final offset = list.track.offset;
    if (offset.isEmpty) return;
    final resized =
        list.box.size != list.size && now - offset.startMs > _pauseMs;
    if (!resized && offset.length < _mostPoints) return;
    _close(context);
    final next = _open(context, root, now);
    if (next == null) return;
    next
      ..track.offset.add(now, [offset.last(0)])
      ..pictured = list.pictured
      ..stoppedMs = list.stoppedMs
      ..ran = list.ran;
    _live[context] = next;
  }

  /// The list that spoke, or null when what it shows is private or not on
  /// view, or when it goes at a slant. Its box is the one of [boxMs].
  _LiveList? _open(BuildContext context, RenderBox root, int boxMs) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final ticking = TickerMode.getValuesNotifier(context);
    if (!ticking.value.enabled) return null;
    ScrollableState? found;
    var private = MaskRoutes.menuOpen;
    // Whether it is in what the next list up scrolls: the two that make a
    // table that goes both ways are one inside the other and share one view.
    var held = false;
    final around = <int>[];
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is NabrilaMask || widget is EditableText) private = true;
      if (element is RenderObjectElement) {
        held = held || element.renderObject is RenderAbstractViewport;
      } else if (element is StatefulElement &&
          element.state is ScrollableState) {
        final state = element.state as ScrollableState;
        if (found == null) {
          found = state;
        } else if (held) {
          around.add(_markOf(state).id);
        }
        held = false;
      }
      return !private;
    });
    final list = found;
    if (private || list == null) return null;

    final shown = shownOf(box, root);
    if (shown == null || shown.width < 24 || shown.height < 24) return null;
    final transform = box.getTransformTo(root);
    // Where one pixel of the list, along its axis, takes on the screen.
    final step =
        MatrixUtils.transformPoint(
          transform,
          list.position.axis == Axis.vertical
              ? const Offset(0, 1)
              : const Offset(1, 0),
        ) -
        MatrixUtils.transformPoint(transform, Offset.zero);
    final vertical = step.dy.abs() > step.dx.abs();
    final (along, across) = vertical ? (step.dy, step.dx) : (step.dx, step.dy);
    if (along.abs() < 0.01 || across.abs() > along.abs() * 0.05) return null;
    final mark = _markOf(list);
    final track = ListTrack(
      id: mark.id,
      around: around,
      box: boxUnits(shown, root.size),
      vertical: vertical,
    );
    tracks.add(track);
    if (tracks.length > _mostTracks) tracks.removeAt(0);
    return _LiveList(
      track: track,
      mark: mark,
      list: list,
      box: box,
      boxMs: boxMs,
      ticking: ticking,
      // A list that starts at the bottom (a chat) counts the other way.
      pull: axisDirectionIsReversed(list.position.axisDirection)
          ? -along
          : along,
      screen: root.size,
    );
  }
}
