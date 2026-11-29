import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../masking/mask_shape.dart';
import '../native_views.dart';
import 'replay_codec.dart';
import 'replay_masks.dart';
import 'replay_options.dart';

/// One picture of the app, already masked and encoded.
class ReplayFrame {
  const ReplayFrame({
    required this.at,
    required this.bytes,
    required this.width,
    required this.height,
    this.format = 'jpeg',
  });

  final DateTime at;
  final Uint8List bytes;
  final int width;
  final int height;

  /// `jpeg` from the native encoder, or `png` where it is missing.
  final String format;
}

/// What the recorder did and what it cost the phone. A summary goes with
/// every report (`replay.cost`), so the team sees how the replay behaves on
/// the phone that sent it. Only the last [window] frames are measured.
class ReplayStats {
  static const int window = 600;

  /// Time spent on the UI thread per frame: the mask scan and the `toImage`
  /// call. This is the part that can make the app stutter.
  final List<int> syncMicros = [];

  /// From the capture to the encoded frame being ready (mostly off the UI
  /// thread).
  final List<int> totalMicros = [];

  /// Encoded size of every frame that was produced.
  final List<int> bytes = [];

  /// Frames that fell back to PNG because the native encoder was missing.
  int png = 0;

  int skippedSame = 0;
  int skippedFrozen = 0;
  int failures = 0;

  void record({
    required int syncMicros,
    required int totalMicros,
    required int bytes,
  }) {
    for (final (list, value) in [
      (this.syncMicros, syncMicros),
      (this.totalMicros, totalMicros),
      (this.bytes, bytes),
    ]) {
      if (list.length >= window) list.removeAt(0);
      list.add(value);
    }
  }

  Map<String, Object?> toJson() => {
    'frames': bytes.length,
    'skippedSame': skippedSame,
    'skippedFrozen': skippedFrozen,
    'failures': failures,
    'png': png,
    'syncMicros': _summary(syncMicros),
    'totalMicros': _summary(totalMicros),
    'bytes': _summary(bytes),
  };

  static Map<String, int> _summary(List<int> values) {
    if (values.isEmpty) return const {};
    final sorted = [...values]..sort();
    int at(double p) => sorted[((sorted.length - 1) * p).round()];
    return {
      'p50': at(0.5),
      'p90': at(0.9),
      'p99': at(0.99),
      'max': sorted.last,
    };
  }
}

/// While a person acts (a tap or a screen change), frames come this often
/// for [burstLength], so the screens and states in between are kept.
const Duration burstInterval = Duration(milliseconds: 400);

/// How long frames stay [burstInterval] apart after a tap or screen change.
const Duration burstLength = Duration(seconds: 2);

/// Shortest time between two frames, even for the one a tap asks for.
const Duration minFrameGap = Duration(milliseconds: 100);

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
class ReplayRecorder with WidgetsBindingObserver {
  ReplayRecorder({
    this.options = const NabrilaReplay(),
    this._codec = const ReplayCodec(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final NabrilaReplay options;

  final ReplayCodec _codec;
  final DateTime Function() _clock;
  final ListQueue<ReplayFrame> _frames = ListQueue<ReplayFrame>();
  final ReplayStats stats = ReplayStats();

  BuildContext? Function()? _boundary;
  Timer? _timer;
  int _bytes = 0;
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
        if (!_running || _timer != null) return;
        if (!ok) return detach();
        _timer = Timer.periodic(tickInterval, (_) => _tick());
      }),
    );
  }

  void detach() {
    _running = false;
    _timer?.cancel();
    _timer = null;
    _boundary = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  /// Stops taking frames (while the report sheet is open) and keeps them.
  void pause() => _paused = true;

  void resume() {
    _paused = false;
    _dirty = true;
  }

  void clear() {
    _frames.clear();
    _bytes = 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _dirty = true;
  }

  void _onFrame(Duration _) {
    if (!_ownFrame) _dirty = true;
  }

  /// A tap ([tap] true) or a screen change. Frames come every
  /// [burstInterval] for [burstLength]; a tap also takes one right away.
  void interaction({bool tap = false}) {
    if (!_running) return;
    _burstUntil = _clock().add(burstLength);
    if (!tap) return;
    _anchor = true;
    _tick();
  }

  /// How long to wait after the last frame before taking the next one.
  Duration _wait(DateTime now) {
    if (_anchor) return minFrameGap;
    final until = _burstUntil;
    if (until != null && now.isBefore(until)) {
      return burstInterval < options.frameInterval
          ? burstInterval
          : options.frameInterval;
    }
    return options.frameInterval;
  }

  void _tick() {
    if (!_running || _paused || _busy || !_foreground) return;
    if (!_dirty && !_anchor) return;
    final now = _clock();
    final last = _last;
    if (last != null && now.difference(last) < _wait(now)) return;
    final keep = _anchor;
    _askedAt = now;
    _busy = true;
    _dirty = false;
    _anchor = false;
    _ownFrame = true;
    // Captured right after a frame is painted, when the tree is clean.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _ownFrame = false;
      unawaited(_capture(keep: keep) ?? Future<void>.value());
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
        return null;
      }
      final density =
          ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
      ratio = math.min(
        math.min(1.0, density),
        options.maxSide / math.max(box.size.width, box.size.height),
      );
      pending = box.toImage(pixelRatio: ratio);
    } on Object {
      stats.failures++;
      _busy = false;
      return null;
    }
    sync.stop();
    return _finish(
      pending,
      scan.shapes,
      scan.native,
      ratio,
      at,
      sync,
      total,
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
      total.stop();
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
      while (_frames.length > options.maxFrames ||
          _bytes > options.maxMemoryBytes) {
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

/// Frames frozen when the person opened the report, and the instant their
/// `tMs` count from (the same origin as the events).
class ReplayTake {
  ReplayTake({
    required this.frames,
    required this.origin,
    this.quality = 0.5,
    this.cost,
    this._codec = const ReplayCodec(),
  });

  final List<ReplayFrame> frames;
  final DateTime origin;

  /// What recording cost the phone ([ReplayStats.toJson]), sent with the
  /// report so the team sees it.
  final Map<String, Object?>? cost;

  /// Video quality, above 0 up to 1.
  final double quality;
  final ReplayCodec _codec;
  Future<ReplayVideo?>? _video;

  /// The frames as one H.264 video, or null without the native encoder.
  /// Called as soon as the report sheet opens, so the video is usually
  /// ready by the time the person taps send; later calls reuse it. With
  /// [newest], only that many of the last frames go in, and nothing is kept.
  Future<ReplayVideo?> video({int? newest}) {
    if (newest != null) return _build(newest);
    return _video ??= _build(null);
  }

  Future<ReplayVideo?> _build(int? newest) async {
    // Only JPEGs of the same size as the last frame: a rotation starts over.
    final last = frames.isEmpty ? null : frames.last;
    if (last == null || last.format != 'jpeg') return null;
    var start = frames.length - 1;
    while (start > 0) {
      final f = frames[start - 1];
      if (f.format != 'jpeg' ||
          f.width != last.width ||
          f.height != last.height) {
        break;
      }
      start--;
    }
    if (newest != null) start = math.max(start, frames.length - newest);
    final run = frames.sublist(start);
    if (run.length < 2) return null;
    final times = videoTimes(run);
    final bytes = await _codec
        .video(
          [for (final f in run) f.bytes],
          times,
          last.width,
          last.height,
          quality: quality,
        )
        .timeout(videoTimeout, onTimeout: () => null);
    if (bytes == null) return null;
    return ReplayVideo(bytes: bytes, frames: run, times: times);
  }
}

/// Longest wait for the native video. Some phones' encoders hang (reported
/// on HyperOS); past this the report goes out with single frames instead.
const Duration videoTimeout = Duration(seconds: 8);

/// An MP4 of [frames]; frame `i` is shown at `times[i]` ms of the video.
class ReplayVideo {
  const ReplayVideo({
    required this.bytes,
    required this.frames,
    required this.times,
  });

  final Uint8List bytes;
  final List<ReplayFrame> frames;
  final List<int> times;
}

/// Longest pause the video shows. Nothing changed on screen during a longer
/// one (no frame was taken), so playing it would only be a still picture;
/// the real time of every frame stays in the report.
const int maxVideoGapMs = 1500;

/// Where each frame goes in the video: real gaps, with idle ones shortened
/// to [maxVideoGapMs]. Encoders also spend bits by elapsed time, so a long
/// pause would make the next frame needlessly heavy.
List<int> videoTimes(List<ReplayFrame> frames) {
  final times = <int>[];
  var t = 0;
  for (var i = 0; i < frames.length; i++) {
    if (i > 0) {
      final gap = frames[i].at.difference(frames[i - 1].at).inMilliseconds;
      t += gap.clamp(1, maxVideoGapMs);
    }
    times.add(t);
  }
  return times;
}

/// The newest [frames] whose bytes fit in [budget], oldest first.
List<ReplayFrame> framesWithin(List<ReplayFrame> frames, int budget) {
  final kept = <ReplayFrame>[];
  var used = 0;
  for (final frame in frames.reversed) {
    if (used + frame.bytes.length > budget) break;
    used += frame.bytes.length;
    kept.add(frame);
  }
  return kept.reversed.toList();
}
