import 'dart:convert';
import 'dart:io';

import '../guard.dart';
import 'replay_governor.dart';

/// Keeps what the phone kept up with ([Pace]) in the SDK's private folder, so
/// the replay begins there the next time. Two numbers about the phone and
/// nothing about the person; a build with `enabled: false` deletes them with
/// the rest of the folder.
class PaceStore {
  PaceStore(this._storageDir);

  final Future<Directory?> Function() _storageDir;
  Pace? _kept;

  Future<File?> _file() async {
    final dir = await _storageDir();
    return dir == null ? null : File('${dir.path}/replay/pace.json');
  }

  /// What was kept the last time; null when there is nothing or it is broken.
  /// Never throws.
  Future<Pace?> load() async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return null;
      if (jsonDecode(await file.readAsString())
          case {'v': 1, 'step': final int step, 'patience': final int patience}
          when step >= 0 && step < ReplayGovernor.steps.length) {
        return _kept = Pace(step, patience);
      }
    } on Object {
      // A phone without it begins like any other of its class.
    }
    return null;
  }

  /// Writes [pace] when it is not what the disk already has.
  Future<void> save(Pace pace) => SdkGuard.runAsync('replay.pace', () async {
    if (pace == _kept) return;
    final file = await _file();
    if (file == null) return;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({'v': 1, 'step': pace.step, 'patience': pace.patience}),
      flush: true,
    );
    await tmp.rename(file.path);
    _kept = pace;
  });
}
