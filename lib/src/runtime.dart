import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'background.dart';
import 'delivery.dart';
import 'events.dart';
import 'events_store.dart';
import 'guard.dart';
import 'json_preview.dart';
import 'manifest.dart';
import 'redaction.dart';
import 'remote_config.dart';
import 'loop_store.dart';
import 'masking/mask_touches.dart';
import 'performance/light_switch.dart';
import 'performance/performance_meter.dart';
import 'replay/pace_store.dart';
import 'replay/replay_recorder.dart';
import 'watched_call.dart';

const String defaultEndpoint = 'https://nabrila.com';

/// Whether reports may go to [endpoint]: only over `https://`, except a
/// server on this machine (or the Android emulator's view of it) in a
/// [debug] build. The key of a paid plan travels in the clear otherwise.
bool isAllowedEndpoint(String endpoint, {bool debug = kDebugMode}) {
  final uri = Uri.tryParse(endpoint);
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  const local = {'localhost', '127.0.0.1', '::1', '10.0.2.2'};
  return debug && uri.scheme == 'http' && local.contains(uri.host);
}

/// The SDK's own HTTP client. It ignores `HttpOverrides.global`: a QA build
/// that trusts any certificate or routes through an intercepting proxy for
/// its own calls never sends the report key that way.
@visibleForTesting
http.Client sdkHttpClient() => IOClient(
  HttpOverrides.runWithHttpOverrides(HttpClient.new, _NoOverrides()),
);

class _NoOverrides extends HttpOverrides {}

/// Live state of an enabled SDK: credentials, ring buffer and active route.
/// It exists only when `Nabrila.run` was called with `enabled: true`.
class NabrilaRuntime {
  NabrilaRuntime({
    required this.appKey,
    String endpoint = defaultEndpoint,
    http.Client? client,
    DateTime Function()? clock,
    this._storageDir,
    this.keepKeyOnDevice = false,
  }) : endpoint = _trimSlash(endpoint),
       client = client ?? debugClientFactory?.call() ?? sdkHttpClient(),
       _clock = clock ?? DateTime.now,
       _wallClock = clock ?? DateTime.now;

  static NabrilaRuntime? _current;

  /// The client of a runtime made without one, for tests: the config the
  /// scope asks for after the first frame must never reach a real server.
  @visibleForTesting
  static http.Client Function()? debugClientFactory;

  /// The enabled runtime, or null while the SDK is off, also when it turned
  /// itself off after internal errors or by the remote switch ([SdkGuard]).
  /// Not exported.
  static NabrilaRuntime? get current => SdkGuard.isOff ? null : _current;

  static set current(NabrilaRuntime? runtime) => _current = runtime;

  /// The runtime that was started, even if the SDK is off now: whoever has
  /// to let go of what it started (the scope) reads it here.
  static NabrilaRuntime? get installed => _current;

  final String appKey;
  final String endpoint;
  final http.Client client;

  /// When true, the report key never leaves the phone, even if the server
  /// says the plan keeps it (`Nabrila.run(keepKeyOnDevice: true)`).
  final bool keepKeyOnDevice;

  /// Wall time includes time asleep. Clamp backward jumps to keep events ordered.
  final DateTime Function() _clock;

  /// Time of retries, which outlive the app and are kept on disk.
  final DateTime Function() _wallClock;
  final Future<Directory?> Function()? _storageDir;
  final EventBuffer buffer = EventBuffer();

  /// Pairs the app adds with `Nabrila.setContext`, sent with every report.
  final Map<String, String> context = {};

  /// Whether shaking the phone opens the capture flow.
  bool shake = true;

  /// False when the remote switch turned the network capture off
  /// (`sdk.network` of the config): no HTTP call is recorded.
  bool captureNetwork = true;

  /// Sends reports and keeps the ones that could not go out yet.
  late final ReportDelivery delivery = ReportDelivery(
    client: client,
    endpoint: endpoint,
    appKey: appKey,
    clock: _wallClock,
    storageDir: _storageDir,
    keepKeyOnDevice: keepKeyOnDevice,
    onSent: (result, key, endpoint, appKey) => unawaited(
      sent.remember(
        id: result.id,
        key: key,
        endpoint: endpoint,
        appKey: appKey,
        expiresAt: result.expiresAt,
      ),
    ),
  );

  /// The reports this phone sent, kept on disk with their keys.
  late final LoopStore sent = LoopStore(
    storageDir: _storageDir ?? defaultStorageDir,
    clock: _wallClock,
  );

  /// The remote replay switch.
  late final RemoteConfig config = RemoteConfig(
    client: client,
    endpoint: endpoint,
    appKey: appKey,
    storageDir: _storageDir ?? defaultStorageDir,
    clock: _wallClock,
  );

  /// The last events on disk, written when the app goes to the background.
  late final EventsStore stored = EventsStore(
    _storageDir ?? defaultStorageDir,
    clock: _wallClock,
  );

  int _writtenVersion = -1;

  /// What the replay learned about this phone, for the next run.
  late final PaceStore paces = PaceStore(_storageDir ?? defaultStorageDir);

  /// The fingers on the app, for no picture to show what they lit in a mask.
  late final MaskTouches touches = MaskTouches(now);

  /// Keeps the last moments as masked pictures; null when replay is off.
  ReplayRecorder? replay;

  /// Measures how the app runs; null when the app turned it off.
  PerformanceMeter? performance;

  /// Whether the person testing sees how the app runs, live.
  late final LightSwitch light = LightSwitch(
    false,
    storageDir: _storageDir ?? defaultStorageDir,
  );

  /// Bumped by [clearSession]. A call that started in an earlier session
  /// is dropped when it answers, so it never lands in the next person's
  /// report (SOL #4).
  int session = 0;

  /// Route name set by the navigator observer, if the app uses it.
  String? activeRoute;

  DateTime? _lastEvent;
  DateTime now() {
    final value = _clock();
    final last = _lastEvent;
    if (last != null && value.isBefore(last)) return last;
    return _lastEvent = value;
  }

  void setContext(String key, Object? value) => putContext(context, key, value);

  /// Forgets what was recorded so far (events, the active route and the
  /// replay), for when the signed-in person changes.
  void clearSession() {
    session++;
    buffer.clear();
    onTheWay.clear();
    unawaited(stored.delete());
    activeRoute = null;
    replay?.clear();
    performance?.clear();
    _console.reset();
    _prints.reset();
  }

  /// Writes the events to disk (the app is going to the background). Does
  /// nothing when there is nothing new since the last write. Never throws.
  Future<void> persistEvents() async {
    try {
      if (buffer.length == 0 || buffer.version == _writtenVersion) return;
      _writtenVersion = buffer.version;
      await runInBackground(() => stored.save(buffer.snapshot()));
    } on Object catch (e) {
      _writtenVersion = -1;
      debugPrint('nabrila: could not keep the events: $e');
    }
  }

  /// Puts the events of the last run before the ones recorded so far, so the
  /// next report carries them. A [clearSession] in between drops them.
  Future<void> restoreEvents() async {
    final startedIn = session;
    final older = await stored.load();
    if (older.isEmpty || startedIn != session) return;
    buffer.restore(older);
  }

  /// Null coordinates for a tap inside a `NabrilaMask`. Gives the event, for
  /// whoever follows the finger to say it was a swipe.
  RecordedEvent recordTap({
    required double? xNorm,
    required double? yNorm,
    required String? targetHint,
  }) {
    final tap = RecordedEvent.tap(
      at: now(),
      xNorm: xNorm,
      yNorm: yNorm,
      targetHint: targetHint,
    );
    _backUntil = null;
    buffer.add(tap);
    // The replay keeps the screen as it was pressed, but never a masked key.
    replay?.interaction(tap: xNorm != null);
    return tap;
  }

  /// Until when a change of screen is the doing of the phone's back button.
  DateTime? _backUntil;

  /// The phone's back button was pressed: what it does shows at once.
  void backPressed() =>
      _backUntil = now().add(const Duration(milliseconds: 500));

  /// The phone's back gesture began. The screen leaves when the finger does,
  /// and whoever moves the screen is the only one told of it.
  void backStarted() => _backUntil = now().add(const Duration(seconds: 5));

  /// [painted]: the screen is already on view.
  void recordNavigation({
    required String action,
    required String? fromRoute,
    required String toRoute,
    bool painted = false,
  }) {
    final to = routeName(toRoute);
    activeRoute = to;
    replay?.interaction();
    performance?.screen(to, painted: painted);
    final at = now();
    final back = _backUntil;
    _backUntil = null;
    buffer.add(
      RecordedEvent.navigation(
        at: at,
        system: back != null && !at.isAfter(back),
        action: action,
        fromRoute: fromRoute == null ? null : routeName(fromRoute),
        toRoute: to,
      ),
    );
  }

  /// Keeps a log line with what looks like a secret redacted.
  void recordLog(String level, String message, [String? stackTrace]) =>
      buffer.add(
        RecordedEvent.log(
          at: now(),
          level: level,
          message: redactHead(message, maxLogMessage),
          stackTrace: stackTrace == null ? null : redactHead(stackTrace, 16000),
        ),
      );

  final ConsoleFilter _console = ConsoleFilter();
  final PrintJoiner _prints = PrintJoiner();

  /// A line the app printed. The lines of one multi-line output become a
  /// single event (see [PrintJoiner]). The console dump of a Flutter error
  /// is left out: the error itself is already kept, and its dozens of lines
  /// would push the earlier events out of the buffer.
  void recordPrint(String line) {
    final at = now();
    if (!_console.keep(line)) return _prints.skip(at);
    _prints.add(buffer, at, redactHead(line, maxLogMessage));
  }

  /// Method, sanitized URL, status, duration and sizes. Headers and body
  /// previews are included only when [captureBodies] is true, and always
  /// redacted first. Never throws: a URL it cannot read must not break the
  /// app's own call. [call] is what followed it since it went out, if
  /// something did, and [startedIn] the [session] of then. Returns the event,
  /// to add the response body once it has streamed (see [completeHttp]).
  RecordedEvent? recordHttp({
    required String method,
    required Uri url,
    required int? statusCode,
    required Duration duration,
    int? reqBytes,
    int? resBytes,
    bool captureBodies = false,
    Map<String, Iterable<String>>? reqHeaders,
    Map<String, Iterable<String>>? resHeaders,
    Object? reqBody,
    Object? resBody,
    int? startedIn,
    WatchedCall? call,
  }) {
    final since = call?.session ?? startedIn;
    if (!captureNetwork || (since != null && since != session)) {
      call?.answered(null);
      return null;
    }
    try {
      final event = httpEvent(
        at: now(),
        method: method,
        url: url,
        statusCode: statusCode,
        duration: duration,
        reqBytes: reqBytes,
        resBytes: resBytes,
        reqHeaders: captureBodies && reqHeaders != null
            ? sanitizeHeaders(reqHeaders)
            : null,
        resHeaders: captureBodies && resHeaders != null
            ? sanitizeHeaders(resHeaders)
            : null,
        reqBodyPreview: captureBodies ? bodyPreview(reqBody) : null,
        resBodyPreview: captureBodies ? bodyPreview(resBody) : null,
      );
      buffer.add(event);
      if (call != null) {
        call.answered(event);
      } else {
        performance?.request(duration);
        replay?.answered();
      }
      return event;
    } on Object catch (e) {
      debugPrint('nabrila: could not record an HTTP call: $e');
      call?.answered(null);
      return null;
    }
  }

  RecordedEvent httpEvent({
    required DateTime at,
    required String method,
    required Uri url,
    required int? statusCode,
    required Duration duration,
    int? reqBytes,
    int? resBytes,
    Map<String, String>? reqHeaders,
    Map<String, String>? resHeaders,
    String? reqBodyPreview,
    String? resBodyPreview,
    bool pending = false,
  }) => RecordedEvent.http(
    at: at,
    method: method.toUpperCase(),
    sanitizedUrl: sanitizeUrl(url),
    statusCode: statusCode,
    durationMs: duration.inMilliseconds,
    reqBytes: reqBytes,
    resBytes: resBytes,
    reqHeaders: reqHeaders,
    resHeaders: resHeaders,
    reqBodyPreview: reqBodyPreview,
    resBodyPreview: resBodyPreview,
    pending: pending,
  );

  /// The calls of the app that are on their way.
  final Set<WatchedCall> onTheWay = {};

  /// What a report carries: the events as they are now and, among them, the
  /// calls that somebody is still waiting for.
  EventBuffer freezeEvents() {
    final waiting =
        SdkGuard.run('network.waiting', () => callsWaiting(onTheWay, now())) ??
        const {};
    final begun = {for (final call in waiting.keys) ?call.event};
    final frozen = EventBuffer();
    for (final event in buffer.snapshot()) {
      if (!begun.contains(event)) frozen.add(event.copy());
    }
    waiting.values.forEach(frozen.add);
    return frozen;
  }

  /// Adds the response body to [event] once the app has read it.
  void completeHttp(RecordedEvent event, {String? resBody, int? resBytes}) {
    replay?.answered();
    try {
      final preview = sanitizeBody(resBody);
      if (preview != null) event.fields['resBodyPreview'] = preview;
      if (resBytes != null) event.fields['resBytes'] = resBytes;
    } on Object {
      // The call itself is already recorded.
    }
  }

  static String _trimSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;
}

/// The route name without its query or fragment, with secret path segments
/// (emails, JWTs, long tokens) redacted.
String routeName(String route) {
  final cut = route.indexOf(RegExp('[?#]'));
  final path = cut < 0 ? route : route.substring(0, cut);
  return path.split('/').map(redactPathSegment).join('/');
}

/// Tells apart the lines a program prints from the console dump of a
/// Flutter error: in debug, `══╡ EXCEPTION CAUGHT BY … ╞══` up to its
/// closing rule and the one-line `Another exception was thrown:` after it;
/// in release, the stack frames `debugPrintStack` prints one per line.
class ConsoleFilter {
  bool _inDump = false;

  static final RegExp _frame = RegExp(r'^(#\d+\s|<asynchronous suspension>)');

  bool keep(String line) {
    if (_inDump) {
      if (_closesDump(line)) _inDump = false;
      return false;
    }
    if (line.startsWith('══╡ EXCEPTION CAUGHT BY')) {
      _inDump = true;
      return false;
    }
    return !line.startsWith('Another exception was thrown:') &&
        !_frame.hasMatch(line);
  }

  void reset() => _inDump = false;

  static bool _closesDump(String line) {
    final trimmed = line.trim();
    return trimmed.length >= 10 && trimmed.replaceAll('═', '').isEmpty;
  }
}
