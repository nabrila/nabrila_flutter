import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'guard.dart';
import 'recording_http_client.dart';

/// Records every call made with `HttpClient` of `dart:io`, which is what
/// `package:http` (`IOClient`, `http.get`) and Dio (`IOHttpClientAdapter`)
/// use underneath, so the app does not have to wrap its clients.
///
/// It is installed in `HttpOverrides.global` and chains the overrides that
/// were there before: the client comes from [previous] (a QA build that
/// trusts a proxy keeps doing so) and only then gets wrapped. Calls that the
/// app already records with `NabrilaHttpClient` or `NabrilaDioInterceptor`
/// pass through untouched, so nothing is counted twice; those keep their
/// headers and bodies when the app asked for them. The SDK's own client
/// ignores `HttpOverrides`, so the SDK never records itself.
class NabrilaHttpOverrides extends HttpOverrides {
  NabrilaHttpOverrides(this.previous);

  /// What was in `HttpOverrides.global` before, or null.
  final HttpOverrides? previous;

  /// How deep the chain is being walked to make a client. Inside a walk an
  /// older copy of this hook (one the app's own override wrapped) hands the
  /// call down the chain without wrapping it, so the client is wrapped once
  /// and every override below still runs.
  static int _depth = 0;

  /// More nested walks than any real chain has: an override that builds its
  /// client with `HttpClient()` comes back here; it gets a plain client.
  static const int _maxDepth = 16;

  static NabrilaHttpOverrides? _installed;

  /// How many times the hook went back in front after something replaced it.
  static int _rechained = 0;

  /// A library that puts itself in front on every frame, as this hook does,
  /// would take turns with it forever, the chain growing each time. After
  /// this many turns the hook stays where it is: still in the chain, below.
  static const int _maxRechains = 3;

  /// True once the hook stepped out for good (see [stepOut]).
  static bool _stepped = false;

  /// Puts the hook in `HttpOverrides.global`, in front of whatever is there,
  /// unless it already is. Cheap enough to run on every frame: an app that
  /// sets its own overrides later gets chained again, a few times at most.
  static void install() {
    if (_stepped) return;
    // The root zone reads the global value, never a zone's own overrides.
    final now = Zone.root.run(() => HttpOverrides.current);
    if (now != null && identical(now, _installed)) return;
    if (now is NabrilaHttpOverrides) {
      _installed = now;
      return;
    }
    if (_installed != null) {
      if (_rechained >= _maxRechains) return;
      _rechained++;
    }
    HttpOverrides.global = _installed = NabrilaHttpOverrides(now);
  }

  /// Takes the hook out for the rest of the run: the app's calls go through
  /// the overrides below it, as without the SDK. Used when a call reaches a
  /// member of `HttpClient` this SDK does not know yet (a newer `dart:io`).
  static void stepOut(String why) {
    if (_stepped) return;
    _stepped = true;
    debugPrint('nabrila: the network hook stepped out ($why).');
    final installed = _installed;
    final now = Zone.root.run(() => HttpOverrides.current);
    if (installed != null && identical(now, installed)) {
      HttpOverrides.global = installed.previous;
    }
  }

  /// Whether calls are still recorded (false after [stepOut]).
  static bool get active => !_stepped;

  @visibleForTesting
  static int get debugRechains => _rechained;

  /// Takes the hook out of the chain and forgets every count, for tests.
  @visibleForTesting
  static void debugUninstall() {
    final installed = _installed;
    _installed = null;
    _rechained = 0;
    _stepped = false;
    if (installed == null) return;
    final now = Zone.root.run(() => HttpOverrides.current);
    if (identical(now, installed)) HttpOverrides.global = installed.previous;
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    if (_depth >= _maxDepth) return super.createHttpClient(context);
    final outermost = _depth == 0;
    final HttpClient inner;
    _depth++;
    try {
      inner =
          previous?.createHttpClient(context) ??
          super.createHttpClient(context);
    } finally {
      _depth--;
    }
    // Only the copy that started the walk wraps, and only once.
    if (!outermost || _stepped || inner is RecordingHttpClient) return inner;
    return SdkGuard.run('network.wrap', () => RecordingHttpClient(inner)) ??
        inner;
  }

  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      previous?.findProxyFromEnvironment(url, environment) ??
      super.findProxyFromEnvironment(url, environment);
}
