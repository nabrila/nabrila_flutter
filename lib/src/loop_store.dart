import 'dart:convert';
import 'dart:io';

import 'envelope.dart';
import 'file_store.dart';

/// A report this phone sent, with the link that opens it.
typedef SentReport = ({String id, DateTime sentAt, String link});

/// `loop/sent.json`: the reports this phone sent, each with its id and key.
/// Every read-modify-write runs one at a time.
class LoopStore with SerialStore {
  LoopStore({required this._storageDir, required this._clock});

  final Future<Directory?> Function() _storageDir;
  final DateTime Function() _clock;

  static const int maxReports = 50;
  static const Duration maxAge = Duration(days: 31);

  Future<File?> file() async {
    final dir = await _storageDir();
    return dir == null ? null : File('${dir.path}/loop/sent.json');
  }

  Future<Map<String, Object?>> read(File file) async {
    try {
      return (jsonDecode(await file.readAsString()) as Map)
          .cast<String, Object?>();
    } on Object {
      return {};
    }
  }

  Map<String, Map<String, Object?>> reports(Map<String, Object?> state) {
    final raw = state['reports'];
    if (raw is! Map) return {};
    return {
      for (final e in raw.entries)
        if (e.value is Map)
          '${e.key}': (e.value as Map).cast<String, Object?>(),
    };
  }

  /// Keeps a sent report so the tester can find it again.
  Future<void> remember({
    required String id,
    required List<int> key,
    required String endpoint,
    required String appKey,
    String? expiresAt,
  }) => serial(() async {
    final file = await this.file();
    if (file == null) return;
    final state = await read(file);
    final all = reports(state)
      ..[id] = {
        'key': base64Encode(key),
        'endpoint': endpoint,
        'appKey': appKey,
        'sentAt': _clock().toUtc().toIso8601String(),
        'expiresAt': expiresAt,
      };
    state['reports'] = prune(all);
    await writeAtomic(file, jsonEncode(state));
  });

  /// What can still be opened, newest first. The links are put together here:
  /// nothing is asked of the server and the key does not leave the phone.
  Future<List<SentReport>> list() => serial(() async {
    final file = await this.file();
    if (file == null) return const [];
    final found = <SentReport>[];
    for (final MapEntry(key: id, :value) in prune(
      reports(await read(file)),
    ).entries) {
      try {
        found.add((
          id: id,
          sentAt: DateTime.parse(value['sentAt']! as String),
          link: buildShareLink(
            id: id,
            key: base64Decode(value['key']! as String),
            origin: value['endpoint']! as String,
          ),
        ));
      } on Object {
        // A damaged entry hides itself, not the others.
      }
    }
    return found;
  });

  /// Drops what is too old or expired and keeps the newest [maxReports].
  Map<String, Map<String, Object?>> prune(
    Map<String, Map<String, Object?>> reports,
  ) {
    final now = _clock().toUtc();
    final alive =
        reports.entries.where((e) {
          final sent = DateTime.tryParse('${e.value['sentAt']}');
          final expires = DateTime.tryParse('${e.value['expiresAt']}');
          if (sent == null || now.difference(sent).abs() > maxAge) return false;
          return expires == null || expires.isAfter(now);
        }).toList()..sort(
          (a, b) => '${b.value['sentAt']}'.compareTo('${a.value['sentAt']}'),
        );
    return Map.fromEntries(alive.take(maxReports));
  }

  /// Deletes the file.
  Future<void> delete() => serial(() async {
    final file = await this.file();
    if (file != null && await file.exists()) await file.delete();
  });
}
