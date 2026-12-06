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

/// A recorded event. [fields] already hold plain JSON values; [toJson] adds
/// `kind` and `tMs` (milliseconds since [origin], never negative).
class RecordedEvent {
  RecordedEvent._(this.at, this.kind, this.fields);

  final DateTime at;
  final String kind;
  final Map<String, Object?> fields;

  /// [xNorm] and [yNorm] are relative to the screen, `0..1`. Both are null
  /// for a tap inside a `NabrilaMask` (or if either coordinate is missing/non-finite):
  /// where a finger lands on a masked PIN pad tells the PIN, and the viewer drops
  /// half-null coordinates.
  factory RecordedEvent.tap({
    required DateTime at,
    required double? xNorm,
    required double? yNorm,
    required String? targetHint,
  }) {
    final placed =
        xNorm != null && yNorm != null && xNorm.isFinite && yNorm.isFinite;
    return RecordedEvent._(at, 'tap', {
      'xNorm': placed ? xNorm.clamp(0.0, 1.0) : null,
      'yNorm': placed ? yNorm.clamp(0.0, 1.0) : null,
      'targetHint': targetHint == null ? null : clip(targetHint, _maxHint),
    });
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
  }) => RecordedEvent._(at, 'http', {
    'method': clip(method, 16),
    'sanitizedUrl': clip(sanitizedUrl, _maxUrl),
    'statusCode': ?statusCode,
    'durationMs': durationMs < 0 ? 0 : durationMs,
    'reqBytes': ?reqBytes,
    'resBytes': ?resBytes,
    if (reqHeaders != null && reqHeaders.isNotEmpty) 'reqHeaders': reqHeaders,
    if (resHeaders != null && resHeaders.isNotEmpty) 'resHeaders': resHeaders,
    if (reqBodyPreview != null)
      'reqBodyPreview': clip(reqBodyPreview, _maxBodyPreview),
    if (resBodyPreview != null)
      'resBodyPreview': clip(resBodyPreview, _maxBodyPreview),
  });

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

  /// Puts [event] in place of the newest one. Events are never changed in
  /// place, so a snapshot already taken keeps what it had.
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

  /// The instant `tMs` counts from, or null while empty.
  DateTime? get origin => _events.isEmpty ? null : _events.first.at;

  /// Chronological JSON; `tMs` counts from the oldest kept event.
  List<Map<String, Object?>> toJson() {
    if (_events.isEmpty) return const [];
    final origin = _events.first.at;
    return [for (final e in _events) e.toJson(origin)];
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
