import 'dart:math' as math;
import 'dart:typed_data';

import 'replay_codec.dart';
import 'replay_frame.dart';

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
    // Only JPEGs shaped like the last frame: a rotation or a new aspect
    // ratio starts over, but a smaller scale (the governor's steps) does not.
    final last = frames.isEmpty ? null : frames.last;
    if (last == null ||
        last.format != 'jpeg' ||
        last.width <= 0 ||
        last.height <= 0) {
      return null;
    }
    var start = frames.length - 1;
    while (start > 0 && _sameShape(frames[start - 1], last)) {
      start--;
    }
    if (newest != null) start = math.max(start, frames.length - newest);
    final run = frames.sublist(start);
    if (run.length < 2) return null;
    final times = videoTimes(run);
    // The biggest frame sets the size (the first one on a tie): it gives the
    // sharpest video, and a smaller frame is enlarged when encoded.
    final size = run.reduce(
      (a, b) => b.width * b.height > a.width * a.height ? b : a,
    );
    Uint8List? bytes;
    try {
      bytes = await _codec
          .video(
            [for (final f in run) f.bytes],
            times,
            size.width,
            size.height,
            quality: quality,
          )
          .timeout(videoTimeout, onTimeout: () => null);
    } on Object {
      bytes = null;
    }
    if (bytes == null || bytes.isEmpty) return null;
    return ReplayVideo(
      bytes: bytes,
      frames: run,
      times: times,
      width: size.width,
      height: size.height,
    );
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
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final List<ReplayFrame> frames;
  final List<int> times;

  /// Size of the video's pictures.
  final int width;
  final int height;
}

/// How much the aspect ratio of two frames may differ and still be the same
/// screen (pixel rounding at each scale). Same in the native cores.
const double aspectTolerance = 0.02;

/// Whether [f] is a JPEG with the orientation and aspect ratio of [last].
bool _sameShape(ReplayFrame f, ReplayFrame last) {
  if (f.format != 'jpeg' ||
      f.width <= 0 ||
      f.height <= 0 ||
      last.width <= 0 ||
      last.height <= 0) {
    return false;
  }
  if ((f.width > f.height) != (last.width > last.height)) return false;
  final ratio = last.width / last.height;
  return (f.width / f.height - ratio).abs() <= aspectTolerance * ratio;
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
  if (budget <= 0) return const [];
  final kept = <ReplayFrame>[];
  var used = 0;
  for (final frame in frames.reversed) {
    if (used + frame.bytes.length > budget) break;
    used += frame.bytes.length;
    kept.add(frame);
  }
  return kept.reversed.toList();
}
