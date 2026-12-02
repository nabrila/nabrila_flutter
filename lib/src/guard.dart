import 'dart:async';

import 'package:flutter/foundation.dart';

/// The one place where an error of the SDK itself stops (T-50): a bug in
/// Nabrila must never reach the app that embeds it.
///
/// Every entry point the app or Flutter can call (the `Nabrila` functions,
/// the scope's callbacks, the interceptors, the navigator observer, the
/// shake, the lifecycle hooks and the chained error handlers) runs its own
/// work through [run] or [runAsync]. An error inside is caught, counted and
/// never rethrown. After [maxInternalErrors] of them in one session the SDK
/// turns itself off until the next start: [isOff] becomes true,
/// `NabrilaRuntime.current` answers null, so no button shows, nothing is
/// recorded, the interceptors pass straight through and nothing is
/// uploaded. Reports already saved stay on disk.
///
/// Only the SDK's own work goes inside a guard. What belongs to the app
/// (the error a chained handler passes on, the response of its request) is
/// called outside it, so the app sees exactly what it would see without the
/// SDK.
abstract final class SdkGuard {
  /// Internal errors tolerated in one session; the one that reaches it turns
  /// the SDK off.
  static const int maxInternalErrors = 5;

  static int _errors = 0;
  static String? _reason;

  /// True once the SDK is off for this run; scopes listen to it to let go of
  /// the button, the recorder and the drain.
  static final ValueNotifier<bool> off = ValueNotifier<bool>(false);

  static bool get isOff => off.value;

  /// Internal errors counted in this session.
  static int get errors => _errors;

  /// Why the SDK is off (an internal error count or the remote switch).
  static String? get reason => _reason;

  /// Runs [body] and returns its value, or null when it threw (the error is
  /// counted, never rethrown) or the SDK is off. A [body] that must run to
  /// let go of something even when the SDK is off passes [evenIfOff].
  static T? run<T>(String where, T Function() body, {bool evenIfOff = false}) {
    if (isOff && !evenIfOff) return null;
    try {
      return body();
    } on Object catch (error, stack) {
      record(where, error, stack);
      return null;
    }
  }

  /// [run] for asynchronous work: the returned future never fails.
  static Future<T?> runAsync<T>(
    String where,
    Future<T> Function() body, {
    bool evenIfOff = false,
  }) async {
    if (isOff && !evenIfOff) return null;
    try {
      return await body();
    } on Object catch (error, stack) {
      record(where, error, stack);
      return null;
    }
  }

  /// Counts an internal error that was caught elsewhere. At the limit the
  /// SDK turns itself off.
  static void record(String where, Object error, StackTrace stack) {
    _errors++;
    // Counted and, at the limit, off before anything is printed: printing
    // goes through the app's zone, which is guarded too.
    if (_errors >= maxInternalErrors) {
      disable('$_errors internal errors; last in $where');
    }
    _say('nabrila: internal error in $where: $error');
    if (kDebugMode) _say('$stack');
  }

  /// Straight to the console: the SDK's own report of its failure is never
  /// recorded as an event of the app (the zone's `print` would).
  static void _say(String line) => Zone.root.print(line);

  /// Turns the SDK off for the rest of this run: too many internal errors,
  /// or the server's remote switch. It lasts until the next start.
  static void disable(String why) {
    if (isOff) return;
    _reason = why;
    _say('nabrila: the SDK is off for this run ($why).');
    off.value = true;
  }

  /// Back to a clean session. `Nabrila.run` calls it at every start, so a
  /// Hot Restart or a second start begins with no errors counted.
  static void restart() {
    _errors = 0;
    _reason = null;
    off.value = false;
  }
}
