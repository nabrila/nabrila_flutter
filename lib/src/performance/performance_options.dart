import 'package:flutter/foundation.dart';

/// How the SDK measures the app: `Nabrila.run(performance: …)`.
///
/// By default every report says how smoothly each screen moved, how long it
/// took to answer a tap, to open and to load, and when the app froze. The
/// times come from the engine, which keeps them anyway. While the screen is
/// still, all it does is note the CPU and the memory in use, every 10
/// seconds.
@immutable
class NabrilaPerformance {
  const NabrilaPerformance({this.enabled = true, this.light = false});

  /// Measures nothing.
  static const NabrilaPerformance off = NabrilaPerformance(enabled: false);

  final bool enabled;

  /// Shows a small light over the app, green, yellow or red, that says how
  /// it runs on this phone right now. The person testing can also turn it on
  /// or off from the report. It is never in the screenshot or the replay.
  final bool light;
}
