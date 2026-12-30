import 'dart:async';

import 'native_channel.dart';

/// Runs [work] with time granted by iOS to finish it in the background
/// (about 30 seconds). Android keeps a backgrounded app running anyway. The
/// time is asked for first, and [work] does not wait for the answer.
Future<T> runInBackground<T>(Future<T> Function() work) async {
  final asked = _beginBackground();
  try {
    return await work();
  } finally {
    unawaited(
      asked.then((task) async {
        if (task != null) await quietly(() => nativeApi.endBackground(task));
      }),
    );
  }
}

Future<int?> _beginBackground() async {
  try {
    return await nativeApi.beginBackground();
  } on Object {
    return null;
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
