/// How good a measure is, as the light of the phone and the report say it.
enum Level {
  good,
  fair,
  poor;

  Level worst(Level other) => other.index > index ? other : this;
  Level milder(Level other) => other.index < index ? other : this;
}

/// Where each measure stops being good and where it becomes poor. The viewer
/// has the same limits (`src/lib/engine/performance-rules.ts`) and both are
/// checked against `test/fixtures/performance.json`.
abstract final class PerformanceRules {
  /// From a tap until the app draws again, and how long the screen stays
  /// frozen. Apple: under 100 ms goes unnoticed, from 250 ms on it is a hang.
  /// https://developer.apple.com/documentation/xcode/understanding-user-interface-responsiveness
  static Level answer(num ms) => _of(ms, 100, 250);

  /// Movement of [movingMs] that lost [lostMs] in all. Apple counts what is
  /// lost in each second: under 5 ms is good, past 10 people are bothered.
  /// https://developer.apple.com/videos/play/tech-talks/10855/
  ///
  /// In a short animation one late picture is already past that and nobody
  /// sees it, so a movement is never worse than a single freeze as long as
  /// all it lost.
  static Level smoothness({required num lostMs, required num movingMs}) =>
      _of(lostMs * 1000 / movingMs, 5, 10).milder(answer(lostMs));

  /// Until a screen has everything on it, or a request has its answer. One
  /// second keeps a person's train of thought (Nielsen); past four Google
  /// calls a page poor.
  /// https://www.nngroup.com/articles/response-times-3-important-limits/
  /// https://web.dev/articles/lcp
  static Level wait(num ms) => _of(ms, 1000, 4000);

  /// From the icon to the first picture. Google Play: five seconds from cold
  /// is excessive, and two when the app was still warm.
  /// https://developer.android.com/topic/performance/vitals/launch-time
  static Level start(num ms) => _of(ms, 2000, 5000);

  /// A screen that stays still this long, in ms, is frozen and not only slow.
  static const int stallMs = 100;

  /// Movement shorter than this, in ms, says nothing about smoothness: one
  /// late picture would make it poor.
  static const int leastMovingMs = 500;

  static Level _of(num value, num good, num fair) => value <= good
      ? Level.good
      : value <= fair
      ? Level.fair
      : Level.poor;
}
