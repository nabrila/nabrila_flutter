import 'dart:io';

mixin SerialStore {
  /// Every write and listing runs one at a time: a listing must never see
  /// a report halfway written and take it for a broken one, nor sweep the
  /// temporary file of a write in progress.
  Future<void> _last = Future.value();

  Future<T> serial<T>(Future<T> Function() work) {
    final run = _last.then((_) => work());
    _last = run.then<void>((_) {}, onError: (_) {});
    return run;
  }
}

Future<void> writeAtomic(File file, String text) async {
  await file.parent.create(recursive: true);
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(text, flush: true);
  await tmp.rename(file.path);
}
