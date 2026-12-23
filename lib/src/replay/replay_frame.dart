import 'dart:typed_data';

/// One picture of the app, already masked and encoded.
class ReplayFrame {
  const ReplayFrame({
    required this.at,
    required this.bytes,
    required this.width,
    required this.height,
    this.format = 'jpeg',
    this.changedAt,
  });

  final DateTime at;

  /// When what the picture shows appeared: the picture comes up to a second
  /// later. Null when the app never stopped painting, so nobody can tell.
  final DateTime? changedAt;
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
