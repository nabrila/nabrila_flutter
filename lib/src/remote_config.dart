import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'file_store.dart';
import 'native_channel.dart';
import 'uploader.dart';

/// What the server says about the SDK as a whole (`sdk` of the config).
/// A missing field means on: an older server, or a config never fetched,
/// never turns anything off.
class RemoteSdk {
  const RemoteSdk({this.enabled = true, this.network = true});

  /// False turns the whole SDK off for the run: no button, recording, hooks
  /// or uploads. Reports already saved stay on disk.
  final bool enabled;

  /// False turns the capture of HTTP calls off.
  final bool network;
}

/// The remote switches: Nabrila can turn the replay off for phone models
/// where the native encoder is known to crash, and the whole SDK or its
/// network capture off, without a new build of the app. The answer is kept
/// on the phone and asked again once a day, so what it says applies from the
/// next start on, even offline.
class RemoteConfig {
  RemoteConfig({
    required this.client,
    required this.endpoint,
    required this.appKey,
    required this._storageDir,
    Future<String?> Function()? deviceModel,
    DateTime Function()? clock,
  }) : _deviceModel = deviceModel ?? _nativeModel,
       _clock = clock ?? DateTime.now;

  final http.Client client;
  final String endpoint;
  final String appKey;
  final Future<Directory?> Function() _storageDir;
  final Future<String?> Function() _deviceModel;
  final DateTime Function() _clock;

  /// What the answer kept on disk says about the SDK; on when there is none,
  /// it is for another app key or it cannot be read. Never throws. It reads
  /// the file only: the start of the SDK waits for this, not for the network.
  Future<RemoteSdk> cachedSdk() async {
    try {
      final file = await _file();
      if (file == null) return const RemoteSdk();
      final kept = await _read(file);
      if (kept == null || kept['appKey'] != appKey) return const RemoteSdk();
      return RemoteSdk(
        enabled: kept['sdkEnabled'] != false,
        network: kept['sdkNetwork'] != false,
      );
    } on Object {
      return const RemoteSdk();
    }
  }

  /// Whether a report's link may be shown while it is still being sent
  /// (`linkAtSend`, D57). Only an explicit yes, for this app key and less than
  /// a day old, counts: with anything else the link comes with the answer, as
  /// always. It reads the file only. Never throws.
  Future<bool> linkAtSend() async {
    try {
      final file = await _file();
      final kept = file == null ? null : await _read(file);
      if (kept == null || kept['appKey'] != appKey) return false;
      final fetchedAt = DateTime.tryParse('${kept['fetchedAt']}');
      if (kept['linkAtSend'] != true || fetchedAt == null) return false;
      final age = _clock().toUtc().difference(fetchedAt).abs();
      final refresh = _refreshOf(kept);
      return age < (refresh < _aDay ? refresh : _aDay);
    } on Object {
      return false;
    }
  }

  static const Duration _aDay = Duration(days: 1);

  static Duration _refreshOf(Map<String, Object?>? kept) {
    final raw = kept?['refreshAfterSeconds'];
    return Duration(
      seconds: raw is num && raw.isFinite ? raw.clamp(0, 7 * 86400).toInt() : 0,
    );
  }

  /// Calls [disableReplay] when this phone's model is blocked: first from
  /// the answer kept on disk, then from a fresh one when it is a day old.
  /// Never throws.
  Future<void> apply(
    VoidCallback disableReplay, {
    VoidCallback? enableReplay,
  }) async {
    try {
      final model = (await _deviceModel())?.toLowerCase().trim() ?? '';
      final file = await _file();
      if (file == null) return;
      final kept = await _read(file);
      // The saved block applies at once, but the daily refresh still runs so
      // a model that is no longer blocked can get its replay back. Without a
      // model nothing is blocked, but the SDK's own switches still refresh.
      final wasBlocked = model.isNotEmpty && _blocked(kept, model);
      if (wasBlocked) disableReplay();
      final fetchedAt = DateTime.tryParse('${kept?['fetchedAt']}');
      final refresh = _refreshOf(kept);
      final now = _clock().toUtc();
      if (kept != null &&
          kept['appKey'] == appKey &&
          fetchedAt != null &&
          now.difference(fetchedAt).abs() < refresh) {
        return;
      }
      final fresh = await _fetch();
      if (fresh == null) return;
      fresh['fetchedAt'] = now.toIso8601String();
      await writeAtomic(file, jsonEncode(fresh));
      final nowBlocked = model.isNotEmpty && _blocked(fresh, model);
      if (nowBlocked) {
        if (!wasBlocked) disableReplay();
      } else if (wasBlocked) {
        enableReplay?.call();
      }
    } on Object catch (e) {
      debugPrint('nabrila: could not read the remote config: $e');
    }
  }

  bool _blocked(Map<String, Object?>? config, String model) {
    if (config == null || config['appKey'] != appKey) return false;
    final patterns = config['blockedDevices'];
    if (patterns is! List) return false;
    return patterns.whereType<String>().any((p) => matchesDevice(p, model));
  }

  Future<Map<String, Object?>?> _fetch() async {
    final response = await getConfig(
      client,
      Uri.parse('$endpoint/api/v1/config'),
      appKey,
    );
    if (response.statusCode != 200) return null;
    final json = jsonDecode(utf8.decode(response.bodyBytes));
    if (json is! Map) return null;
    final replay = json['replay'];
    final blocked = replay is Map ? replay['blockedDevices'] : null;
    final refresh = json['refreshAfterSeconds'];
    final sdk = json['sdk'];
    return {
      'appKey': appKey,
      // Only an explicit false turns something off.
      'sdkEnabled': sdk is Map ? sdk['enabled'] != false : true,
      'sdkNetwork': sdk is Map ? sdk['network'] != false : true,
      'blockedDevices': blocked is List
          ? blocked.whereType<String>().toList()
          : const <String>[],
      'linkAtSend': json['linkAtSend'] == true,
      'refreshAfterSeconds': refresh is num
          ? refresh.clamp(300, 7 * 86400).toInt()
          : 86400,
    };
  }

  Future<File?> _file() async {
    final dir = await _storageDir();
    return dir == null ? null : File('${dir.path}/loop/config.json');
  }

  Future<Map<String, Object?>?> _read(File file) async {
    try {
      return (jsonDecode(await file.readAsString()) as Map)
          .cast<String, Object?>();
    } on Object {
      return null;
    }
  }

  static Future<String?> _nativeModel() async {
    try {
      return await nativeApi.deviceModel();
    } on Object {
      return null;
    }
  }
}

/// Whether [model] (`"manufacturer model"`, lowercase) matches [pattern], a
/// lowercase glob where `*` stands for anything. Linear-space two-pointer
/// matcher (immune to regex backtracking on repeated `*`).
bool matchesDevice(String pattern, String model) {
  final p = pattern.toLowerCase();
  var pi = 0;
  var mi = 0;
  var star = -1;
  var match = 0;
  while (mi < model.length) {
    if (pi < p.length && p.codeUnitAt(pi) == model.codeUnitAt(mi)) {
      pi++;
      mi++;
    } else if (pi < p.length && p.codeUnitAt(pi) == 42 /* '*' */ ) {
      star = pi++;
      match = mi;
    } else if (star != -1) {
      pi = star + 1;
      mi = ++match;
    } else {
      return false;
    }
  }
  while (pi < p.length && p.codeUnitAt(pi) == 42 /* '*' */ ) {
    pi++;
  }
  return pi == p.length;
}
