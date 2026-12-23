import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../guard.dart';
import '../masking/mask_shape.dart';
import '../masking/mask_touches.dart';
import '../masking/mask_zones.dart';
import '../native_views.dart';
import '../performance/frame_judge.dart' show OwnWork;
import '../performance/performance_meter.dart';
import '../phone_class.dart';
import 'pace_log.dart';
import 'pace_store.dart';
import 'replay_codec.dart';
import 'replay_masks.dart';
import 'replay_frame.dart';
import 'replay_governor.dart';
import 'replay_motion.dart';
import 'replay_options.dart';
import 'replay_take.dart';

export 'replay_frame.dart';
export 'replay_take.dart';

/// While a person acts (a tap or a screen change), frames come this often
/// for [burstLength], so the screens and states in between are kept.
const Duration burstInterval = Duration(milliseconds: 400);

/// How long frames stay [burstInterval] apart after a tap or screen change.
const Duration burstLength = Duration(seconds: 2);

/// Shortest time between two frames, even for the one a tap asks for.
const Duration minFrameGap = Duration(milliseconds: 100);

/// Pixels a picture has at the most for each one the app is laid out in.
/// Phones draw two to four; at one, small text is hard to read once the video
/// is compressed, and at two every picture weighs almost twice as much for
/// little more.
const double mostDensity = 1.5;

/// Shortest time between two pictures of a list on the move.
const Duration scrollGap = Duration(milliseconds: 200);

/// How much of itself a list may scroll before it needs a new picture. Under
/// one, so every picture overlaps the one before it.
const double scrollStep = 0.6;

/// The same on a phone that struggles: as few pictures as leave no part of the
/// list unseen.
const double slowScrollStep = 0.85;

/// Shortest time between two pictures on a phone that struggles, except for
/// the one a tap asks for.
const Duration slowGap = Duration(milliseconds: 300);

/// How many pictures that nobody could guess such a phone takes in a row
/// before it goes back to its pace: what a fling needs.
const int slowBurst = 3;

/// How long the app goes without painting before the next change counts as a
/// new one, and not as more of the last.
const Duration stillness = Duration(milliseconds: 120);

/// How often the recorder asks the phone about battery saver, heat, memory
/// and free disk. Rare and off the UI path: the answers change slowly.
const Duration signalsInterval = Duration(seconds: 10);

/// What the app gets to show what the network just answered before a picture is
/// taken of it: a few frames.
const Duration answerTime = Duration(milliseconds: 80);

/// Past this the answer is old news, and also how often they are pictured
/// when they keep coming.
const Duration answerStale = Duration(seconds: 1);

/// How often the recorder checks whether a frame is due. Short, so a frame
/// comes when it is due and not up to a whole check later.
const Duration tickInterval = Duration(milliseconds: 100);

/// Keeps the last moments of the app as small masked JPEGs, in memory.
///
/// It copies what Flutter itself painted (`RenderRepaintBoundary.toImage`),
/// so the phone asks for no permission and nothing outside the app is seen.
/// A picture is taken only when a frame was painted since the last one, at
/// most once per [interval]; an idle app costs nothing. A tap also takes one
/// right away, kept even when it looks like the last one: the video then
/// shows what was pressed at the moment it was pressed, and a pause before a
/// tap ends there instead of rushing into it. For [burstLength] after a tap
/// or a screen change, frames come every [burstInterval], and an answer of the
/// network gets one as soon as the app can have shown it. Masks are painted on
/// the copy, never on screen. Frames never touch the disk or the network
/// until the person sends a report.
///
/// The pictures show the screens at rest and [motion] measures what happens
/// between them: no picture is taken while a screen slides in or out, one is
/// taken as soon as it stops, and a list on the move is pictured by the
/// distance it covers, not by the clock.
///
/// It never slows the app to keep recording (T-52): every capture is timed
/// and fed to a [ReplayGovernor], which with the phone's own signals (read
/// every [signalsInterval]) lowers the size and then the rate, pauses, or
/// drops the video of the report. What it learns about the phone is kept for the
/// next run ([PaceStore]), and the report says when something held the replay
/// back ([PaceLog]).
class ReplayRecorder with WidgetsBindingObserver {
  ReplayRecorder({
    this.options = const NabrilaReplay(),
    this._codec = const ReplayCodec(),
    DateTime Function()? clock,
    this._meter,
    this._paces,
    MaskTouches? touches,
  }) : _clock = clock ?? DateTime.now,
       _touches = touches ?? MaskTouches(clock ?? DateTime.now),
       _governor = ReplayGovernor(
         baseIntervalMs: options.frameInterval.inMilliseconds,
       ) {
    _mode = _governor.mode(_signals);
  }

  final NabrilaReplay options;

  final ReplayCodec _codec;

  /// Told what the recorder takes from the app, so the report never counts it
  /// as the app's.
  final PerformanceMeter? _meter;

  /// Where what it learns about the phone is kept, if anywhere.
  final PaceStore? _paces;
  final DateTime Function() _clock;

  /// Whether a finger may have lit something inside a mask.
  final MaskTouches _touches;
  final ListQueue<ReplayFrame> _frames = ListQueue<ReplayFrame>();
  final ReplayStats stats = ReplayStats();
  final ReplayGovernor _governor;
  final PaceLog _pace = PaceLog();

  /// How the app moves between two pictures. Only measured while there are
  /// pictures to move.
  late final ReplayMotion motion = ReplayMotion(
    clock: _clock,
    root: () {
      final box = _recording ? _boundary?.call()?.findRenderObject() : null;
      return box is RenderBox ? box : null;
    },
  );
  Signals _signals = const Signals();
  late ReplayMode _mode;
  Timer? _signalsTimer;

  BuildContext? Function()? _boundary;

  /// The check that looks for a due frame every [tickInterval]. It sleeps
  /// (null) while the app is still: a frame or a tap wakes it, on the same
  /// beat it would have had if it never slept ([_align], [_gridOrigin]).
  Timer? _timer;
  Timer? _align;
  DateTime? _gridOrigin;
  bool _started = false;
  int _bytes = 0;
  int _generation = 0;
  bool _running = false;
  bool _hooked = false;
  bool _paused = false;
  bool _foreground = true;

  bool get _recording => _running && !_paused && _foreground && !_mode.paused;
  bool _busy = false;
  bool _dirty = true;
  bool _ownFrame = false;
  bool _anchor = false;

  /// Something just stopped moving: the screen it left is worth a picture.
  bool _settled = false;
  DateTime? _last;
  DateTime? _askedAt;

  /// When the app was last pictured, also when that picture looked like the one
  /// before and was dropped: up to then nothing had changed.
  DateTime? _seenAt;

  /// When the pictures taken in a row would have ended at the pace of a phone
  /// that struggles ([slowBurst]).
  DateTime? _owedUntil;

  /// When the app last painted, and when it began to after being still.
  DateTime? _paintedAt;
  DateTime? _stirredAt;
  DateTime? _burstUntil;

  /// The newest answer of the network nobody has pictured yet, and when one
  /// was last pictured.
  DateTime? _answeredAt;
  DateTime? _newsAt;

  /// How the replay records right now (size, rate, pause, video).
  ReplayMode get mode => _mode;

  /// False when the phone is short of disk: the report then goes without a
  /// video, never failing.
  bool get videoAllowed => _mode.videoAllowed;

  /// The frames to send with a report made now, or null when there are none
  /// or the phone is short of disk: the report then goes without a video and
  /// never fails for it. [firstEvent] is when the oldest event happened, null
  /// without any. The whole report counts its `tMs` from the `origin` of the
  /// take, the oldest of that event and the first frame: a video that starts
  /// before the first tap keeps those moments.
  ReplayTake? takeFor(DateTime? firstEvent) {
    if (_frames.isEmpty || !videoAllowed) return null;
    final taken = frames;
    final first = taken.first.at;
    // A whole millisecond, as the movement is measured. With what an event
    // brings below it, every picture would be told one millisecond early, and
    // a list that flies goes three pixels in that time.
    final oldest = firstEvent != null && firstEvent.isBefore(first)
        ? firstEvent
        : first;
    final start = DateTime.fromMillisecondsSinceEpoch(
      oldest.millisecondsSinceEpoch,
      isUtc: oldest.isUtc,
    );
    return ReplayTake(
      frames: taken,
      origin: start,
      quality: options.videoQuality,
      cost: stats.toJson(),
      motion: SdkGuard.run<Map<String, Object?>?>(
        'replay.motion',
        () => motion.toJson(start, from: taken.first.at),
      ),
      pace: _pace.toJson(start, from: first, until: _clock()),
    );
  }

  /// Frames kept right now, oldest first.
  List<ReplayFrame> get frames => List.unmodifiable(_frames);

  /// Starts recording what is painted under the `RepaintBoundary` whose
  /// context [boundary] returns.
  void attach(BuildContext? Function() boundary) {
    _boundary = boundary;
    if (_running) return;
    _running = true;
    WidgetsBinding.instance.addObserver(this);
    _hook();
    unawaited(
      _codec.supported().then((ok) {
        if (!_running || _started) return;
        if (!ok) return detach();
        _started = true;
        _gridOrigin = _clock();
        _startChecks();
        unawaited(_begin());
        unawaited(readSignals());
        _signalsTimer = Timer.periodic(
          signalsInterval,
          (_) => unawaited(readSignals()),
        );
      }),
    );
  }

  /// Hears of every painted frame. There is no way to stop, so only once.
  void _hook() {
    if (_hooked) return;
    _hooked = true;
    WidgetsBinding.instance.addPersistentFrameCallback(_onFrame);
  }

  /// Tells the governor where a phone like this one begins. It does not hold
  /// up the first pictures: they count more than what is remembered.
  Future<void> _begin() => SdkGuard.runAsync('replay.begin', () async {
    final phone = await _codec.phoneClass() ?? PhoneClass.normal;
    _governor.begin(phone, await _paces?.load());
    _setMode();
  });

  /// Asks the phone how it is doing and updates [mode]. Never throws.
  Future<void> readSignals() async {
    try {
      _signals = await _codec.signals();
      _setMode();
      await _meter?.phoneSays(_signals);
    } on Object {
      // The mode stays as it was.
    }
  }

  void _setMode() {
    _mode = _governor.mode(_signals);
    _pace.note(_clock(), _mode);
    if (_mode.paused) motion.rest();
  }

  void detach() {
    _running = false;
    _generation++;
    _started = false;
    _gridOrigin = null;
    _timer?.cancel();
    _timer = null;
    _align?.cancel();
    _align = null;
    _signalsTimer?.cancel();
    _signalsTimer = null;
    motion.rest();
    _boundary = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  /// Stops taking frames (while the report sheet is open) and keeps them.
  void pause() {
    _paused = true;
    motion.rest();
  }

  void resume() {
    _paused = false;
    _dirty = true;
    _wake();
  }

  void clear() {
    _generation++;
    _frames.clear();
    _seenAt = null;
    _bytes = 0;
    motion.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    SdkGuard.run('replay.lifecycle', () {
      _foreground = state == AppLifecycleState.resumed;
      if (_foreground) {
        _dirty = true;
        _wake();
        // The phone may have changed while the app was away.
        unawaited(readSignals());
      } else {
        // Whatever was moving stops being seen now.
        motion.rest();
        final learned = _governor.pace;
        if (learned != null) unawaited(_paces?.save(learned));
      }
    });
  }

  void _onFrame(Duration _) {
    if (!_ownFrame) _stir();
    if (_recording) _measure();
    final own = _ownFrame;
    final due = _due;
    _due = null;
    due?.call();
    if (own) return;
    _dirty = true;
    _wake();
  }

  /// Takes the picture that was asked for. Right after the paint and not once
  /// the frame ends: by then the app may have scrolled what it just painted,
  /// and the masks would go where it is going to be.
  void Function()? _due;

  void _stir() {
    final now = _clock();
    final last = _paintedAt;
    if (last == null || now.difference(last) > stillness) _stirredAt = now;
    _paintedAt = now;
  }

  /// When what is on screen at [at] appeared: the app began to paint after
  /// being still or, if it was painting all along (a spinner), it stopped.
  /// Null when it never stopped, so nobody can tell.
  DateTime? _changedBy(DateTime at) {
    final painted = _paintedAt;
    var stirred = _stirredAt;
    if (painted == null || stirred == null || painted.isAfter(at)) return null;
    // Nothing was pictured while someone typed on a mask. What is there now may
    // have come with the last key, and it is not told before.
    final typed = _touches.leftAt;
    if (typed != null && typed.isAfter(stirred) && !typed.isAfter(painted)) {
      stirred = typed;
    }
    final seen = _seenAt;
    if (seen == null || stirred.isAfter(seen)) return stirred;
    return at.difference(painted) > stillness ? painted : null;
  }

  /// Reads where things are after a painted frame, and asks for a picture
  /// when one is due by distance or because the screen came to rest.
  void _measure() => SdkGuard.run('replay.motion', () {
    if (motion.onFrame()) _settled = true;
    if (!motion.scrolling || motion.travelled < _scrollStep) return;
    _dirty = true;
    _wake();
    _tick();
  });

  void _startChecks() {
    _timer = Timer.periodic(tickInterval, (_) => _check());
  }

  /// One beat of the check: take a frame if one is due, and go back to sleep
  /// if the app is still and nothing is being captured.
  void _check() => SdkGuard.run('replay.tick', () {
    _tick();
    if (!_dirty && !_anchor && !_busy) {
      _timer?.cancel();
      _timer = null;
    }
  });

  /// Something wants a frame ([_dirty] or [_anchor] was just set): if the
  /// check is asleep, it wakes at its next beat, the one it would have had if
  /// it had been running all along, so a frame is never taken later than it
  /// would have been.
  void _wake() {
    final origin = _gridOrigin;
    if (!_started || origin == null || _timer != null || _align != null) {
      return;
    }
    final sinceStart = _clock().difference(origin);
    final intoBeat = sinceStart.inMicroseconds % tickInterval.inMicroseconds;
    // Never a negative or empty wait (the clock went back, or this is the
    // very instant of a beat that has just passed).
    final wait = sinceStart.isNegative || intoBeat == 0
        ? tickInterval
        : tickInterval - Duration(microseconds: intoBeat);
    _align = Timer(wait, () {
      _align = null;
      if (!_started) return;
      _startChecks();
      _check();
    });
  }

  /// A tap ([tap] true) or a screen change. Frames come every
  /// [burstInterval] for [burstLength]; a tap also takes one right away.
  void interaction({bool tap = false}) {
    SdkGuard.run('replay.interaction', () {
      if (!_running) return;
      _burstUntil = _clock().add(burstLength);
      if (!tap) return;
      _anchor = true;
      _wake();
      _tick();
    });
  }

  /// The network just answered the app: what it paints next is likely about
  /// that. While a spinner turns, nothing else tells when an error came up, and
  /// the replay would show it once everything stopped.
  void answered() {
    if (_running) _answeredAt = _clock();
  }

  /// Whether the app has had the time to show an answer nobody pictured.
  bool _hasNews(DateTime now) {
    final answered = _answeredAt;
    if (answered == null) return false;
    final since = now.difference(answered);
    if (since.isNegative || since > answerStale) _answeredAt = null;
    return _answeredAt != null && since >= answerTime;
  }

  /// How long to wait after the last frame before taking the next one.
  Duration _wait(DateTime now) {
    if (_anchor) return minFrameGap;
    final interval = Duration(milliseconds: _mode.intervalMs);
    if (motion.scrolling) {
      return motion.travelled < _scrollStep ? interval : _soon(now, scrollGap);
    }
    if (_settled) return _soon(now, minFrameGap);
    if (_hasNews(now)) {
      final last = _newsAt;
      final often = last != null && now.difference(last).abs() < answerStale;
      return _soon(now, often ? burstInterval : minFrameGap);
    }
    // A phone that struggles gets no bursts.
    if (_struggles) return interval;
    final until = _burstUntil;
    if (until != null) {
      final remaining = until.difference(now);
      // Ignore a stale future window if the clock jumped backwards past burstLength.
      if (remaining > Duration.zero && remaining <= burstLength) {
        return burstInterval < interval ? burstInterval : interval;
      }
    }
    return interval;
  }

  /// Whether the governor spaced the pictures out.
  bool get _struggles =>
      _mode.intervalMs > options.frameInterval.inMilliseconds;

  double get _scrollStep => _struggles ? slowScrollStep : scrollStep;

  /// The pace a phone that struggles can hold for the pictures that nobody
  /// could guess.
  Duration get _spacing => Duration(milliseconds: _mode.intervalMs ~/ 4);

  /// The wait for what nobody could tell from the pictures around it: a
  /// screen that came to rest, what the network answered, or the part of a
  /// list that was not seen yet. It is [usual] or, on a phone that struggles,
  /// [slowGap] for [slowBurst] in a row and then [_spacing]: a list goes by in a
  /// second, and one that never stops costs no more than that pace.
  Duration _soon(DateTime now, Duration usual) {
    if (!_struggles) return usual;
    final gap = usual > slowGap ? usual : slowGap;
    final last = _last;
    final owed = _owedUntil;
    if (last == null || owed == null) return gap;
    final ahead = owed.difference(now);
    // More than that is not a debt: the clock went back, or the pace changed.
    if (ahead <= _spacing * (slowBurst - 1) || ahead > _spacing * slowBurst) {
      return gap;
    }
    final wait = now.difference(last) + ahead - _spacing * (slowBurst - 1);
    return wait > gap ? wait : gap;
  }

  /// Counts a picture nobody could guess towards [slowBurst].
  void _owe(DateTime now) {
    final owed = _owedUntil;
    final ahead = owed?.difference(now) ?? Duration.zero;
    final from = ahead > Duration.zero && ahead <= _spacing * slowBurst
        ? ahead
        : Duration.zero;
    _owedUntil = now.add(from + _spacing);
  }

  void _tick() {
    if (!_recording || _busy) return;
    if (!_dirty && !_anchor) return;
    // Half way between two screens there is nothing worth keeping.
    if (motion.screenMoving) return;
    if (_maskLit) {
      // Once it goes out, the screen it left is worth a picture.
      _settled = true;
      return;
    }
    final now = _clock();
    final last = _last;
    if (last != null) {
      final elapsed = now.difference(last);
      if (!elapsed.isNegative && elapsed < _wait(now)) return;
    }
    final keep = _anchor;
    if (!keep && (motion.scrolling || _settled || _hasNews(now))) _owe(now);
    if (_hasNews(now)) {
      _answeredAt = null;
      _newsAt = now;
    }
    _askedAt = now;
    _busy = true;
    _dirty = false;
    _anchor = false;
    _settled = false;
    _ownFrame = true;
    // Captured right after a frame is painted, when the tree is clean.
    _due = () {
      _ownFrame = false;
      if (SdkGuard.isOff) {
        _busy = false;
        return;
      }
      try {
        unawaited(_capture(keep: keep) ?? Future<void>.value());
      } on Object catch (error, stack) {
        _busy = false;
        SdkGuard.record('replay.capture', error, stack);
      }
    };
    _meter?.willDraw();
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Whether a picture would tell what a finger does in a mask, and it is
  /// worth waiting: which key glows, or what is carried out of it.
  bool get _maskLit {
    if (_touches.carries) return true;
    if (!_touches.waits) return false;
    if (_touches.presses) return true;
    final box = _boundary?.call()?.findRenderObject();
    return box is RenderBox && box.hasSize && MaskZones.inView(box);
  }

  /// Takes one frame right now, as the timer would. Tests only.
  @visibleForTesting
  Future<void> debugCaptureNow(
    BuildContext? Function() boundary, {
    bool keep = false,
  }) async {
    _boundary = boundary;
    _running = true;
    _hook();
    _busy = true;
    _askedAt = null;
    await _capture(keep: keep);
  }

  /// How long the recorder would wait after the last frame at [now]. Tests
  /// only.
  @visibleForTesting
  Duration debugWaitAt(DateTime now) => _wait(now);

  /// Must not be async: the mask scan and `toImage` have to see the same
  /// frame, with no gap between them. Returns the rest of the work, or null
  /// when no frame was taken. With [keep] the frame stays even when it looks
  /// like the last one (a tap marks the moment).
  Future<void>? _capture({bool keep = false}) {
    final context = _boundary?.call();
    final box = context?.findRenderObject();
    // The app may have left the foreground since the frame was scheduled:
    // copying a surface that is being torn down crashes some GPU drivers
    // (Impeller on Vulkan and GLES).
    if (!_running ||
        !_foreground ||
        context is! Element ||
        box is! RenderRepaintBoundary ||
        !box.hasSize ||
        box.size.isEmpty) {
      _busy = false;
      return null;
    }
    // A list on the move is where the last frame left it, not where it will
    // be when the picture is ready.
    final at = motion.scrolling ? motion.frameAt : _clock();
    final changedAt = _changedBy(at);
    final total = Stopwatch()..start();
    final sync = Stopwatch()..start();
    final startedAt = developer.Timeline.now;
    final MaskScan scan;
    final Future<ui.Image> pending;
    final double ratio;
    try {
      // The finger may have come down since the picture was asked for.
      final lit = _maskLit;
      scan = scanMasks(
        context,
        box,
        maskText: options.maskAllText,
        maskImages: options.maskAllImages,
        touches: _touches,
      );
      if (scan.frozen || lit) {
        if (scan.frozen) stats.skippedFrozen++;
        _dirty = true;
        _anchor = _anchor || keep;
        _busy = false;
        _wake();
        return null;
      }
      final density =
          ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
      ratio =
          math.min(
            math.min(mostDensity, density),
            options.maxSide / math.max(box.size.width, box.size.height),
          ) *
          _mode.scale;
      pending = box.toImage(pixelRatio: ratio);
      motion.pictured(at);
    } on Object {
      stats.failures++;
      _busy = false;
      return null;
    }
    sync.stop();
    final work = OwnWork(startedAt, developer.Timeline.now);
    _meter?.log.ownWork(work);
    final generation = _generation;
    return _finish(
      pending,
      work,
      scan.shapes,
      scan.native,
      ratio,
      at,
      sync,
      total,
      changedAt: changedAt,
      generation: generation,
      keep: keep,
    );
  }

  Future<void> _finish(
    Future<ui.Image> pending,
    OwnWork work,
    List<MaskShape> shapes,
    List<Rect> native,
    double ratio,
    DateTime at,
    Stopwatch sync,
    Stopwatch total, {
    required DateTime? changedAt,
    required int generation,
    bool keep = false,
  }) async {
    try {
      final raw = await pending;
      work.end = developer.Timeline.now;
      final width = raw.width;
      final height = raw.height;
      var image = raw;
      if (shapes.isNotEmpty || native.isNotEmpty) {
        image = await paintOver(
          raw,
          shapes,
          ratio,
          paintExtra: (canvas) =>
              paintNativePlaceholders(canvas, native, ratio),
        );
      }
      final Uint8List? bytes;
      final String format;
      try {
        (bytes, format) = await _encode(image);
      } finally {
        image.dispose();
      }
      if (bytes == null) {
        stats.failures++;
        return;
      }
      // Drop the frame if clear() or detach() ran while encoding was in flight.
      if (generation != _generation || !_running) return;
      total.stop();
      // The governor hears how long the whole capture took, to step down
      // when the phone is slow and back up when it is fast again.
      _governor.captured(total.elapsedMicroseconds / 1000, _signals);
      _setMode();
      stats.record(
        syncMicros: sync.elapsedMicroseconds,
        totalMicros: total.elapsedMicroseconds,
        bytes: bytes.length,
      );
      if (format == 'png') stats.png++;
      // Spaced from the check that asked for it, not from the capture a few
      // milliseconds later: else every frame slips one check (1.1 s, not 1).
      _last = _askedAt ?? at;
      _seenAt = at;
      final same = _frames.isNotEmpty && listEquals(_frames.last.bytes, bytes);
      if (same && !keep) {
        stats.skippedSame++;
        return;
      }
      _frames.addLast(
        ReplayFrame(
          at: at,
          // A kept copy shares the bytes of the frame it repeats.
          bytes: same ? _frames.last.bytes : bytes,
          width: width,
          height: height,
          format: format,
          changedAt: changedAt,
        ),
      );
      _bytes += bytes.length;
      while (_frames.isNotEmpty &&
          (_frames.length > options.maxFrames ||
              _bytes > options.maxMemoryBytes)) {
        _bytes -= _frames.removeFirst().bytes.length;
      }
    } on Object {
      stats.failures++;
    } finally {
      _busy = false;
    }
  }

  /// JPEG through the native encoder, PNG from the engine when it is missing.
  Future<(Uint8List?, String)> _encode(ui.Image image) async {
    final raw = await image.toByteData();
    if (raw != null) {
      final jpeg = await _codec.jpeg(
        raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
        image.width,
        image.height,
        quality: options.imageQuality,
      );
      if (jpeg != null) return (jpeg, 'jpeg');
    }
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return (
      png?.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      'png',
    );
  }
}
