import 'dart:async';

import 'native_channel.dart';

/// Runs [work] with time granted by iOS to finish it in the background
/// (about 30 seconds). Android keeps a backgrounded app running anyway.
Future<T> runInBackground<T>(Future<T> Function() work) async {
  int? task;
  try {
    task = await nativeApi.beginBackground();
  } on Object {
    task = null;
  }
  try {
    return await work();
  } finally {
    if (task != null) {
      unawaited(nativeApi.endBackground(task).catchError((_) {}));
    }
  }
}

/// Runs [work] and ignores its failure: the report is still on disk and the
/// drain will find it.
Future<void> quietly(Future<void> Function() work) async {
  try {
    await work();
  } on Object {
    // Still on disk.
  }
}
