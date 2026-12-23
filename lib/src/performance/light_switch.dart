import 'dart:io';

import 'package:flutter/foundation.dart';

/// Whether the light of the performance is on: what the app asked for until
/// the person testing chooses, and from then on what they chose, also after
/// closing the app.
class LightSwitch extends ValueNotifier<bool> {
  LightSwitch(super.value, {required this._storageDir});

  final Future<Directory?> Function() _storageDir;
  bool _chosen = false;

  Future<File?> _file() async {
    final dir = await _storageDir();
    return dir == null ? null : File('${dir.path}/performance/light');
  }

  /// Reads what the person chose the last time.
  Future<void> restore() async {
    final file = await _file();
    if (file == null || !await file.exists()) return;
    final on = await file.readAsString() == 'on';
    if (!_chosen) value = on;
  }

  Future<void> choose(bool on) async {
    _chosen = true;
    value = on;
    final file = await _file();
    if (file == null) return;
    await file.parent.create(recursive: true);
    await file.writeAsString(on ? 'on' : 'off', flush: true);
  }
}
