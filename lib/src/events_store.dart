import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'events.dart';

/// Keeps the last events on disk while the app is in the background, so a
/// report made after the system killed the app still carries what led up to
/// it (T-53). Events are redacted when they are recorded; the file lives in
/// the app's private folder, never backed up, and is deleted with
/// `Nabrila.clearSession` and by a build with `enabled: false`.
class EventsStore {
  EventsStore(this._storageDir, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final Future<Directory?> Function() _storageDir;
  final DateTime Function() _clock;

  /// Events older than this are not restored: a trace from last week
  /// describes another session, not the one before this report.
  static const Duration maxAge = Duration(hours: 6);

  /// Bumped by [delete]; a save that began before it never writes.
  int _generation = 0;
  Future<void> _last = Future<void>.value();

  Future<File?> _file() async {
    final dir = await _storageDir();
    return dir == null ? null : File('${dir.path}/session/events.json');
  }

  Future<T> _serial<T>(Future<T> Function() work) {
    final run = _last.then((_) => work());
    _last = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// Writes [events] (at most [maxEvents], the newest) off the UI thread:
  /// the JSON is encoded in another isolate and written through a temporary
  /// file and a rename, so a kill mid-write never leaves half a file.
  Future<void> save(List<RecordedEvent> events) {
    final generation = _generation;
    final kept = events.length > maxEvents
        ? events.sublist(events.length - maxEvents)
        : events;
    final payload = <String, Object?>{
      'v': 1,
      'savedAt': _clock().toUtc().toIso8601String(),
      'events': [for (final e in kept) e.toStored()],
    };
    return _serial(() async {
      if (generation != _generation) return;
      final file = await _file();
      if (file == null) return;
      final text = await _encodeOff(payload);
      if (generation != _generation) return;
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(file.path);
    });
  }

  /// The events of the last save, oldest first; empty when there is none, it
  /// is older than [maxAge] or it is broken. Never throws.
  Future<List<RecordedEvent>> load() => _serial(() async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return const <RecordedEvent>[];
      final text = await file.readAsString();
      final json = await _decodeOff(text);
      if (json is! Map) return const <RecordedEvent>[];
      if (json['v'] != null && json['v'] != 1) return const <RecordedEvent>[];
      final savedAt = DateTime.tryParse('${json['savedAt']}');
      if (savedAt == null ||
          _clock().toUtc().difference(savedAt).abs() > maxAge) {
        return const <RecordedEvent>[];
      }
      final stored = json['events'];
      if (stored is! List) return const <RecordedEvent>[];
      final events = [for (final e in stored) ?RecordedEvent.fromStored(e)];
      return events.length > maxEvents
          ? events.sublist(events.length - maxEvents)
          : events;
    } on Object {
      return const <RecordedEvent>[];
    }
  });

  /// Deletes the file, and stops a save that is still on its way.
  Future<void> delete() {
    _generation++;
    return _serial(() async {
      try {
        final file = await _file();
        if (file != null && await file.exists()) await file.delete();
        final tmp = file == null ? null : File('${file.path}.tmp');
        if (tmp != null && await tmp.exists()) await tmp.delete();
      } on Object {
        // Nothing to delete, or the disk refuses.
      }
    });
  }
}

// Top-level on purpose: a closure made inside the store would carry the store
// (and its futures) into the other isolate, which cannot receive them.
Future<String> _encodeOff(Map<String, Object?> payload) =>
    Isolate.run(() => jsonEncode(payload));

Future<Object?> _decodeOff(String text) => Isolate.run(() => jsonDecode(text));
