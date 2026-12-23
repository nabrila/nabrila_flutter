import 'dart:async';
import 'dart:io' show HttpClientResponse;

import 'events.dart';
import 'guard.dart';
import 'performance/screen_visit.dart' show Request;
import 'runtime.dart';

/// A request of the app from the moment it goes out until its body has been
/// read, whoever records it (the automatic hook, `NabrilaHttpClient` or
/// `NabrilaDioInterceptor`). A screen that waits for it is not complete, and
/// one that never comes back is the first thing a report has to tell.
class WatchedCall {
  WatchedCall._(this._runtime, this.method, this.url)
    : session = _runtime.session,
      _measured = _runtime.performance?.callStarts() {
    _goesOn();
  }

  /// Null for a call the SDK does not look at: its own, or any of them when
  /// it is off or the app keeps the network to itself.
  static WatchedCall? start(String method, Uri url) =>
      SdkGuard.run<WatchedCall?>('network.start', () {
        final runtime = NabrilaRuntime.current;
        if (runtime == null || !runtime.captureNetwork) return null;
        if (url.toString().startsWith(runtime.endpoint)) return null;
        return WatchedCall._(runtime, method, url);
      });

  final NabrilaRuntime _runtime;
  final String method;
  final Uri url;
  final int session;
  final Stopwatch watch = Stopwatch()..start();
  final Request? _measured;

  /// What the report has of it since its answer began.
  RecordedEvent? event;
  bool _reading = false;

  /// Its answer began to arrive, or it failed: [event] is what was recorded.
  void answered(RecordedEvent? event) {
    this.event = event;
    _end();
  }

  /// The app gave up on it before sending it.
  void dropped() => _end();

  void _end() {
    _runtime.onTheWay.remove(this);
    _runtime.performance?.callEnds(_measured);
    // An image that loads is no event, and asks for no picture of its own.
    if (event != null) _runtime.replay?.answered();
  }

  void _goesOn() {
    final all = _runtime.onTheWay;
    if (session == _runtime.session) all.add(this);
    // An app that opens requests and never sends them does not fill it up.
    if (all.length > 60) all.remove(all.first);
  }

  /// The app began to read the body.
  void _read() {
    _reading = true;
    _goesOn();
    _measured?.end = null;
  }

  /// The body was read whole, broke or was let go half way.
  void _done() {
    if (!_reading) return;
    _reading = false;
    _end();
    final event = this.event;
    if (event != null && session == _runtime.session) {
      _runtime.buffer.took(event, watch.elapsed, at: _runtime.now());
    }
  }

  /// [body] as it is, for the app to read, telling this call when it starts
  /// and when it ends. One that the app never reads ended with its headers.
  Stream<List<int>> follow(Stream<List<int>> body) {
    late final StreamSubscription<List<int>> reading;
    late final StreamController<List<int>> out;
    out = StreamController(
      sync: true,
      onListen: () {
        SdkGuard.run('network.read', _read);
        reading = body.listen(
          out.add,
          onError: out.addError,
          onDone: () {
            SdkGuard.run('network.done', _done);
            unawaited(out.close());
          },
        );
      },
      onPause: () => reading.pause(),
      onResume: () => reading.resume(),
      onCancel: () {
        SdkGuard.run('network.done', _done);
        return reading.cancel();
      },
    );
    return out.stream;
  }

  /// A body that goes on for as long as the app listens (server-sent events)
  /// keeps no screen waiting.
  static bool neverEnds(HttpClientResponse response) =>
      response.headers.contentType?.mimeType == 'text/event-stream';

  /// The call as it is [at] the moment of a report, on its way still.
  RecordedEvent asOf(DateTime at) {
    final known = event;
    final soFar = watch.elapsed;
    return known != null
        ? known.waiting(at, soFar)
        : _runtime.httpEvent(
            at: at,
            method: method,
            url: url,
            statusCode: null,
            duration: soFar,
            pending: true,
          );
  }
}

/// The [calls] a report tells apart, as they are [at] that moment: whoever
/// reports has been waiting for a while, and one from long ago is a channel
/// the app keeps open and no answer that somebody waits for.
Map<WatchedCall, RecordedEvent> callsWaiting(
  Iterable<WatchedCall> calls,
  DateTime at,
) {
  final waiting = calls
      .where((call) => call.watch.elapsed >= const Duration(seconds: 1))
      .where((call) => call.watch.elapsed <= const Duration(minutes: 5))
      .toList();
  return {
    for (final call in waiting.reversed.take(10).toList().reversed)
      call: call.asOf(at),
  };
}
