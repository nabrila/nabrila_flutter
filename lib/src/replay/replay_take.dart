import 'dart:async';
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
    this.motion,
    this.pace,
    this._codec = const ReplayCodec(),
  });

  final List<ReplayFrame> frames;
  final DateTime origin;

  /// What recording cost the phone ([ReplayStats.toJson]), sent with the
  /// report so the team sees it.
  final Map<String, Object?>? cost;

  /// How the app moved between the frames (`ReplayMotion.toJson`).
  final Map<String, Object?>? motion;

  /// When something held the replay back, and why (`PaceLog.toJson`).
  final List<Map<String, Object?>>? pace;

  /// Video quality, above 0 up to 1.
  final double quality;
  final ReplayCodec _codec;
  Future<ReplayVideo?>? _video;

  /// The videos of only the last frames, by how many go in.
  final Map<int, Future<ReplayVideo?>> _shorter = {};

  /// The frames as one H.264 video, or null without the native encoder.
  /// Called as soon as the report sheet opens, so the video is usually
  /// ready by the time the person taps send; later calls reuse it. With
  /// [newest], only that many of the last frames go in: one that could not
  /// be made is tried again by the next call.
  Future<ReplayVideo?> video({int? newest}) {
    if (newest == null) return _video ??= _build(null);
    return _shorter[newest] ??= _build(newest).then((video) {
      if (video == null) unawaited(_shorter.remove(newest));
      return video;
    });
  }

  /// The video to send in at most [budget] bytes: while it is too long, it
  /// keeps halving to the newest frames. The flow calls it before the send, with
  /// what the screenshot leaves, so the send finds the video made; the
  /// drawings change that, and the send may need one more. [wanted], asked
  /// before each shorter video, says whether anybody still waits for it.
  Future<ReplayVideo?> fitting(int budget, {bool Function()? wanted}) async {
    var fit = await video();
    while (fit != null && fit.bytes.length > budget) {
      final fewer = fit.frames.length ~/ 2;
      if (fewer < 2 || !(wanted?.call() ?? true)) return null;
      fit = await video(newest: fewer);
    }
    return fit;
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
            bitrate: videoBitrate(times),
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
  if (f.format != 'jpeg' || f.width <= 0 || f.height <= 0) {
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

/// What each picture may weigh in the video of an Android phone that only
/// takes a bitrate, and the least that bitrate goes down to. On iOS the native
/// side works out what each picture needs.
const int videoPictureBytes = 6000;
const int minVideoBitrate = 40000;

/// Bits per second for a video with a picture at each of [times]. A bitrate
/// spends by the second, so a burst would share what one picture needs.
int videoBitrate(List<int> times) {
  if (times.isEmpty) return minVideoBitrate;
  // The last picture stays for one more second.
  final ms = times.last + 1000;
  return math.max(
    minVideoBitrate,
    videoPictureBytes * 8 * times.length * 1000 ~/ ms,
  );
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
