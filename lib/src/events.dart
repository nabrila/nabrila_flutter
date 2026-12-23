/// Event kinds of `ReportManifestV1` (architecture.md, section 3.4).
library;

import 'dart:async';

/// Ring buffer capacity: the viewer keeps the last 150 events too.
const int maxEvents = 150;

/// Longest log message kept; a joined multi-line print stops growing here.
const int maxLogMessage = 4000;

/// Lines printed closer than this to the previous one belong to the same
/// output: `debugPrint` splits a text by `\n` and prints its lines one
/// after another in the same loop.
const Duration printJoinWindow = Duration(milliseconds: 2);
const int _maxStackTrace = 16000;
const int _maxAction = 40;
const int _maxBodyPreview = 8000;
const int _maxRoute = 300;
const int _maxUrl = 2000;
const int _maxHint = 80;

/// [value] cut to at most [max] UTF-16 units, never in the middle of a
/// character: half an emoji is not valid Unicode and breaks the viewer.
String clip(String value, int max) {
  if (max <= 0) return '';
  if (value.length <= max) return value;
  var end = max;
  if (end > 0 && _isHighSurrogate(value.codeUnitAt(end - 1))) end--;
  return value.substring(0, end);
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// Which way a finger set off.
enum SwipeWay {
  up,
  down,
  left,
  right;

  /// [dx] and [dy] are what it moved, with y growing downwards.
  static SwipeWay of(double dx, double dy) =>
      dx.abs() > dy.abs() ? (dx > 0 ? right : left) : (dy > 0 ? down : up);
}

/// A recorded event. [fields] already hold plain JSON values; [toJson] adds
/// `kind` and `tMs` (milliseconds since [origin], never negative).
class RecordedEvent {
  RecordedEvent._(this.at, this.kind, this.fields);

  /// When it happened; for a request, when its answer had arrived.
  DateTime at;
  final String kind;
  final Map<String, Object?> fields;

  /// [xNorm] and [yNorm] are relative to the screen, `0..1`. Both are null
  /// for a tap inside a `NabrilaMask` (or if either coordinate is missing/non-finite):
  /// where a finger lands on a masked PIN pad tells the PIN, and the viewer drops
  /// half-null coordinates.
  ///
  /// It is noted when the finger lands. If it goes on to drag something, [swipe]
  /// says which way, never for a tap without a position.
  factory RecordedEvent.tap({
    required DateTime at,
    required double? xNorm,
    required double? yNorm,
    required String? targetHint,
    SwipeWay? swipe,
  }) {
    final placed =
        xNorm != null && yNorm != null && xNorm.isFinite && yNorm.isFinite;
    return RecordedEvent._(at, 'tap', {
      'xNorm': placed ? xNorm.clamp(0.0, 1.0) : null,
      'yNorm': placed ? yNorm.clamp(0.0, 1.0) : null,
      'targetHint': targetHint == null ? null : clip(targetHint, _maxHint),
      if (placed && swipe != null) 'swipe': swipe.name,
    });
  }

  /// The finger of this tap turned out to be dragging something.
  void swiped(SwipeWay way) {
    if (kind == 'tap' && fields['xNorm'] != null) fields['swipe'] = way.name;
  }

  factory RecordedEvent.navigation({
    required DateTime at,
    required String action,
    required String? fromRoute,
    required String toRoute,
  }) => RecordedEvent._(at, 'navigation', {
    'action': clip(action, _maxAction),
    if (fromRoute != null) 'fromRoute': clip(fromRoute, _maxRoute),
    'toRoute': clip(toRoute, _maxRoute),
  });

  /// [level] is one of `debug`, `info`, `warn`, `error`.
  factory RecordedEvent.log({
    required DateTime at,
    required String level,
    required String message,
    String? stackTrace,
  }) => RecordedEvent._(at, 'log', {
    'level': level,
    'message': clip(message, maxLogMessage),
    if (stackTrace != null) 'stackTrace': clip(stackTrace, _maxStackTrace),
  });

  /// Everything in [fields] must already be sanitized (see `redaction.dart`).
  factory RecordedEvent.http({
    required DateTime at,
    required String method,
    required String sanitizedUrl,
    required int? statusCode,
    required int durationMs,
    int? reqBytes,
    int? resBytes,
    Map<String, String>? reqHeaders,
    Map<String, String>? resHeaders,
    String? reqBodyPreview,
    String? resBodyPreview,
    bool pending = false,
  }) => RecordedEvent._(at, 'http', {
    'method': clip(method, 16),
    'sanitizedUrl': clip(sanitizedUrl, _maxUrl),
    'statusCode': ?statusCode,
    'durationMs': durationMs < 0 ? 0 : durationMs,
    if (pending) 'pending': true,
    'reqBytes': ?reqBytes,
    'resBytes': ?resBytes,
    if (reqHeaders != null && reqHeaders.isNotEmpty) 'reqHeaders': reqHeaders,
    if (resHeaders != null && resHeaders.isNotEmpty) 'resHeaders': resHeaders,
    if (reqBodyPreview != null)
      'reqBodyPreview': clip(reqBodyPreview, _maxBodyPreview),
    if (resBodyPreview != null)
      'resBodyPreview': clip(resBodyPreview, _maxBodyPreview),
  });

  /// As it is now: a request changes until its body has been read.
  RecordedEvent copy() => RecordedEvent._(at, kind, {...fields});

  /// This request as it is [at] the moment of a report that does not wait for
  /// the rest of its body.
  RecordedEvent waiting(DateTime at, Duration soFar) => RecordedEvent._(
    at,
    kind,
    {...fields, 'durationMs': soFar.inMilliseconds, 'pending': true},
  );

  /// What [EventsStore] writes to disk: [at] as an absolute instant, the
  /// fields as they are (already redacted).
  Map<String, Object?> toStored() => {
    'kind': kind,
    'at': at.toUtc().toIso8601String(),
    'fields': fields,
  };

  /// Reads what [toStored] wrote; null when it is not an event of this SDK.
  /// Routes through the same constructors as a new event so every type check
  /// and size limit applies again.
  static RecordedEvent? fromStored(Object? json) {
    if (json is! Map) return null;
    final kind = json['kind'];
    final at = DateTime.tryParse('${json['at']}');
    final fields = json['fields'];
    if (kind is! String || at == null || fields is! Map) return null;
    String? text(Object? v) => v is String ? v : null;
    double? real(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
    int? whole(Object? v) =>
        v is int ? v : (v is num && v.isFinite ? v.toInt() : null);
    Map<String, String>? strings(Object? v) {
      if (v is! Map) return null;
      final out = <String, String>{};
      for (final entry in v.entries) {
        if (entry.key is String && entry.value is String) {
          out[entry.key as String] = entry.value as String;
        }
      }
      return out;
    }

    switch (kind) {
      case 'tap':
        return RecordedEvent.tap(
          at: at,
          xNorm: real(fields['xNorm']),
          yNorm: real(fields['yNorm']),
          targetHint: text(fields['targetHint']),
          swipe: SwipeWay.values.asNameMap()[fields['swipe']],
        );
      case 'navigation':
        final action = text(fields['action']);
        final toRoute = text(fields['toRoute']);
        if (action == null || toRoute == null) return null;
        return RecordedEvent.navigation(
          at: at,
          action: action,
          fromRoute: text(fields['fromRoute']),
          toRoute: toRoute,
        );
      case 'log':
        final level = text(fields['level']);
        final message = text(fields['message']);
        if (message == null || level == null || !_logLevels.contains(level)) {
          return null;
        }
        return RecordedEvent.log(
          at: at,
          level: level,
          message: message,
          stackTrace: text(fields['stackTrace']),
        );
      case 'http':
        final method = text(fields['method']);
        final sanitizedUrl = text(fields['sanitizedUrl']);
        if (method == null || sanitizedUrl == null) return null;
        return RecordedEvent.http(
          at: at,
          method: method,
          sanitizedUrl: sanitizedUrl,
          statusCode: whole(fields['statusCode']),
          durationMs: whole(fields['durationMs']) ?? 0,
          reqBytes: whole(fields['reqBytes']),
          resBytes: whole(fields['resBytes']),
          reqHeaders: strings(fields['reqHeaders']),
          resHeaders: strings(fields['resHeaders']),
          reqBodyPreview: text(fields['reqBodyPreview']),
          resBodyPreview: text(fields['resBodyPreview']),
        );
      default:
        return null;
    }
  }

  static const Set<String> _logLevels = {'debug', 'info', 'warn', 'error'};

  Map<String, Object?> toJson(DateTime origin) {
    final ms = at.difference(origin).inMilliseconds;
    return {'kind': kind, 'tMs': ms < 0 ? 0 : ms, ...fields};
  }
}

/// In-memory ring buffer. It is written to disk only when the app goes to
/// the background (see `EventsStore`), already redacted.
class EventBuffer {
  EventBuffer({int capacity = maxEvents})
    : capacity = capacity > 0 ? capacity : 0;

  final int capacity;
  final List<RecordedEvent> _events = [];

  /// Bumped by every change, so a writer can tell nothing is new.
  int version = 0;

  int get length => _events.length;

  /// The newest event, or null while empty.
  RecordedEvent? get last => _events.isEmpty ? null : _events.last;

  /// Puts [event] in place of the newest one.
  void replaceLast(RecordedEvent event) {
    version++;
    if (_events.isEmpty) {
      add(event);
    } else {
      _events[_events.length - 1] = event;
    }
  }

  void add(RecordedEvent event) {
    version++;
    _events.add(event);
    if (_events.length > capacity) {
      _events.removeRange(0, _events.length - capacity);
    }
  }

  /// [request] is in the buffer since its headers arrived: its body [took]
  /// until [at], and its place is among what happened then.
  void took(RecordedEvent request, Duration took, {required DateTime at}) {
    if (!_events.remove(request)) return;
    request
      ..at = at
      ..fields['durationMs'] = took.inMilliseconds;
    add(request);
  }

  List<RecordedEvent> snapshot() => List.unmodifiable(_events);

  void clear() {
    version++;
    _events.clear();
  }

  /// Puts [older] events (restored from an earlier run) before the ones
  /// recorded so far, keeping the newest [capacity]. They do not count as a
  /// change to write down again.
  void restore(List<RecordedEvent> older) {
    _events.insertAll(0, older);
    if (_events.length > capacity) {
      _events.removeRange(0, _events.length - capacity);
    }
  }

  /// When the oldest kept event happened, or null while empty.
  DateTime? get origin => _events.isEmpty ? null : _events.first.at;

  /// Chronological JSON; `tMs` counts from [from], or from the oldest kept
  /// event.
  List<Map<String, Object?>> toJson([DateTime? from]) {
    final start = from ?? origin;
    if (start == null) return const [];
    return [for (final e in _events) e.toJson(start)];
  }
}

/// Joins the lines of one multi-line print (a JSON body, a Crashlytics
/// block) into a single `info` log event instead of one event per line.
///
/// A line joins the open event when it comes in the same synchronous run
/// as the previous line (`debugPrint` prints all the lines of a text in
/// one loop) or within [window] of it, nothing else was recorded in
/// between and the joined message stays within [maxLogMessage]. The time
/// alone is not enough: the first print after a cold start can take a few
/// milliseconds per line. Lines must already be redacted.
class PrintJoiner {
  PrintJoiner({this.window = printJoinWindow});

  final Duration window;
  RecordedEvent? _open;
  DateTime? _lastAt;
  bool _sameRun = false;

  /// Records [line], printed [at], into [buffer].
  void add(EventBuffer buffer, DateTime at, String line) {
    final open = _open;
    final together = _together(at);
    if (open != null && together && identical(buffer.last, open)) {
      final message = open.fields['message']! as String;
      if (message.length + 1 + line.length <= maxLogMessage) {
        final joined = RecordedEvent.log(
          at: open.at,
          level: 'info',
          message: '$message\n$line',
        );
        buffer.replaceLast(joined);
        _open = joined;
        return;
      }
    }
    final event = RecordedEvent.log(at: at, level: 'info', message: line);
    buffer.add(event);
    _open = event;
  }

  /// A line printed [at] that was not kept (part of a Flutter error dump):
  /// it does not break the output it sits in.
  void skip(DateTime at) => _together(at);

  void reset() {
    _open = null;
    _lastAt = null;
    _sameRun = false;
  }

  /// Whether a line printed [at] continues the previous one. Marks the
  /// current synchronous run as printing until its microtasks run.
  bool _together(DateTime at) {
    final previous = _lastAt;
    final diff = previous == null ? null : at.difference(previous);
    final together =
        _sameRun || (diff != null && !diff.isNegative && diff <= window);
    _lastAt = at;
    if (!_sameRun) {
      _sameRun = true;
      scheduleMicrotask(() => _sameRun = false);
    }
    return together;
  }
}
