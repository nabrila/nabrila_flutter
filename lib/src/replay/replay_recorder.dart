import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../guard.dart';
import '../masking/mask_shape.dart';
import '../native_views.dart';
import 'replay_codec.dart';
import 'replay_masks.dart';
import 'replay_frame.dart';
import 'replay_governor.dart';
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

/// How often the recorder asks the phone about battery saver, heat, memory
/// and free disk. Rare and off the UI path: the answers change slowly.
const Duration signalsInterval = Duration(seconds: 10);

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
/// or a screen change, frames come every [burstInterval]. Masks are painted on
/// the copy, never on screen. Frames never touch the disk or the network
/// until the person sends a report.
///
/// It never slows the app to keep recording (T-52): every capture is timed
/// and fed to a [ReplayGovernor], which with the phone's own signals (read
/// every [signalsInterval]) lowers the size and the rate, pauses, or drops
/// the video of the report.
class ReplayRecorder with WidgetsBindingObserver {
  ReplayRecorder({
    this.options = const NabrilaReplay(),
    this._codec = const ReplayCodec(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _governor = ReplayGovernor(
         baseIntervalMs: options.frameInterval.inMilliseconds,
       ) {
    _mode = _governor.mode(_signals);
  }

  final NabrilaReplay options;

  final ReplayCodec _codec;
  final DateTime Function() _clock;
  final ListQueue<ReplayFrame> _frames = ListQueue<ReplayFrame>();
  final ReplayStats stats = ReplayStats();
  final ReplayGovernor _governor;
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
  bool _busy = false;
  bool _dirty = true;
  bool _ownFrame = false;
  bool _anchor = false;
  DateTime? _last;
  DateTime? _askedAt;
  DateTime? _burstUntil;

  /// How the replay records right now (size, rate, pause, video).
  ReplayMode get mode => _mode;

  /// False when the phone is short of disk: the report then goes without a
  /// video, never failing.
  bool get videoAllowed => _mode.videoAllowed;

  /// The frames to send with a report made now, or null when there are none
  /// or the phone is short of disk: the report then goes without a video and
  /// never fails for it. [origin] is the instant `tMs` counts from; when null
  /// (a 0-event report), the first frame's timestamp is used.
  ReplayTake? takeFor(DateTime? origin) {
    if (_frames.isEmpty || !videoAllowed) return null;
    final taken = frames;
    return ReplayTake(
      frames: taken,
      origin: origin ?? taken.first.at,
      quality: options.videoQuality,
      cost: stats.toJson(),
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
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    if (!_hooked) {
      _hooked = true;
      binding.addPersistentFrameCallback(_onFrame);
    }
    unawaited(
      _codec.supported().then((ok) {
        if (!_running || _started) return;
        if (!ok) return detach();
        _started = true;
        _gridOrigin = _clock();
        _startChecks();
        unawaited(readSignals());
        _signalsTimer = Timer.periodic(
          signalsInterval,
          (_) => unawaited(readSignals()),
        );
      }),
    );
  }

  /// Asks the phone how it is doing and updates [mode]. Never throws.
  Future<void> readSignals() async {
    try {
      _signals = await _codec.signals();
      _mode = _governor.mode(_signals);
    } on Object {
      // The mode stays as it was.
    }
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
    _boundary = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  /// Stops taking frames (while the report sheet is open) and keeps them.
  void pause() => _paused = true;

  void resume() {
    _paused = false;
    _dirty = true;
    _wake();
  }

  void clear() {
    _generation++;
    _frames.clear();
    _bytes = 0;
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
      }
    });
  }

  void _onFrame(Duration _) {
    if (_ownFrame) return;
    _dirty = true;
    _wake();
  }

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

  /// How long to wait after the last frame before taking the next one.
  Duration _wait(DateTime now) {
    if (_anchor) return minFrameGap;
    final interval = Duration(milliseconds: _mode.intervalMs);
    // A phone that struggles gets no bursts: the rate the governor chose is
    // the rate.
    if (interval > options.frameInterval) return interval;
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

  void _tick() {
    if (!_running || _paused || _busy || !_foreground || _mode.paused) return;
    if (!_dirty && !_anchor) return;
    final now = _clock();
    final last = _last;
    if (last != null) {
      final elapsed = now.difference(last);
      if (!elapsed.isNegative && elapsed < _wait(now)) return;
    }
    final keep = _anchor;
    _askedAt = now;
    _busy = true;
    _dirty = false;
    _anchor = false;
    _ownFrame = true;
    // Captured right after a frame is painted, when the tree is clean.
    SchedulerBinding.instance.addPostFrameCallback((_) {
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
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Takes one frame right now, as the timer would. Tests only.
  @visibleForTesting
  Future<void> debugCaptureNow(
    BuildContext? Function() boundary, {
    bool keep = false,
  }) async {
    _boundary = boundary;
    _running = true;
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
    final at = _clock();
    final total = Stopwatch()..start();
    final sync = Stopwatch()..start();
    final MaskScan scan;
    final Future<ui.Image> pending;
    final double ratio;
    try {
      scan = scanMasks(
        context,
        box,
        maskText: options.maskAllText,
        maskImages: options.maskAllImages,
      );
      if (scan.frozen) {
        stats.skippedFrozen++;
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
            math.min(1.0, density),
            options.maxSide / math.max(box.size.width, box.size.height),
          ) *
          _mode.scale;
      pending = box.toImage(pixelRatio: ratio);
    } on Object {
      stats.failures++;
      _busy = false;
      return null;
    }
    sync.stop();
    final generation = _generation;
    return _finish(
      pending,
      scan.shapes,
      scan.native,
      ratio,
      at,
      sync,
      total,
      generation: generation,
      keep: keep,
    );
  }

  Future<void> _finish(
    Future<ui.Image> pending,
    List<MaskShape> shapes,
    List<Rect> native,
    double ratio,
    DateTime at,
    Stopwatch sync,
    Stopwatch total, {
    required int generation,
    bool keep = false,
  }) async {
    try {
      final raw = await pending;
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
      _governor.captured(total.elapsedMicroseconds / 1000);
      _mode = _governor.mode(_signals);
      stats.record(
        syncMicros: sync.elapsedMicroseconds,
        totalMicros: total.elapsedMicroseconds,
        bytes: bytes.length,
      );
      if (format == 'png') stats.png++;
      // Spaced from the check that asked for it, not from the capture a few
      // milliseconds later: else every frame slips one check (1.1 s, not 1).
      _last = _askedAt ?? at;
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
